#include "desktop_controls.h"

#include <windows.h>
#include <dpapi.h>
#include <dxgi.h>
#include <flutter/event_channel.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <wrl/client.h>

#include <cmath>
#include <cstdint>
#include <cwchar>
#include <deque>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include "desktop_input.h"
#include "fullscreen_window.h"
#include "hevc_capture.h"
#include "input_mapping.h"
#include "native_hevc_decoder.h"
#include "system_keys.h"

namespace psh {
namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;
using flutter::MethodCall;
using flutter::MethodChannel;
using flutter::MethodResult;

struct DisplayMode {
  MONITORINFOEXW info{};
  DEVMODEW mode{};
};

std::optional<DisplayMode> ReadDisplay(HMONITOR monitor) {
  if (!monitor) return std::nullopt;
  DisplayMode display;
  display.info.cbSize = sizeof(display.info);
  display.mode.dmSize = sizeof(display.mode);
  if (!GetMonitorInfoW(monitor, reinterpret_cast<MONITORINFO*>(&display.info)) ||
      !EnumDisplaySettingsW(display.info.szDevice, ENUM_CURRENT_SETTINGS,
                            &display.mode) ||
      display.mode.dmPelsWidth == 0 || display.mode.dmPelsHeight == 0) {
    return std::nullopt;
  }
  return display;
}

std::optional<DisplayMode> ReadPrimaryDisplay() {
  const auto display =
      ReadDisplay(MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY));
  if (!display || (display->info.dwFlags & MONITORINFOF_PRIMARY) == 0) {
    return std::nullopt;
  }
  return display;
}

std::optional<std::int32_t> FindSourceIndex(const wchar_t* name) {
  for (DWORD index = 0;; ++index) {
    DISPLAY_DEVICEW device{};
    device.cb = sizeof(device);
    if (!EnumDisplayDevicesW(nullptr, index, &device, 0)) {
      return std::nullopt;
    }
    if (std::wcscmp(device.DeviceName, name) == 0 &&
        (device.StateFlags & DISPLAY_DEVICE_PRIMARY_DEVICE) != 0) {
      return static_cast<std::int32_t>(index);
    }
  }
}

std::string ToUtf8(const wchar_t* name) {
  const int length = WideCharToMultiByte(CP_UTF8, 0, name, -1, nullptr, 0,
                                         nullptr, nullptr);
  if (length <= 1) {
    return {};
  }
  std::string converted(static_cast<std::size_t>(length), '\0');
  if (!WideCharToMultiByte(CP_UTF8, 0, name, -1, converted.data(), length,
                           nullptr, nullptr)) {
    return {};
  }
  converted.pop_back();
  return converted;
}

std::optional<DisplayGeometry> DescribeDisplay(
    const std::optional<DisplayMode>& display) {
  if (!display) {
    return std::nullopt;
  }
  const auto* name = display->info.szDevice;
  const auto index = FindSourceIndex(name);
  const auto utf8_name = ToUtf8(name);
  if (!index || utf8_name.empty()) {
    return std::nullopt;
  }
  const auto& mode = display->mode;
  return DisplayGeometry{
      {utf8_name, *index, static_cast<std::int32_t>(mode.dmPelsWidth),
       static_cast<std::int32_t>(mode.dmPelsHeight)},
      mode.dmPosition.x, mode.dmPosition.y,
  };
}

bool MoveCursor(const std::optional<DisplayMode>& display, double x, double y) {
  if (!display) {
    return false;
  }
  const auto& mode = display->mode;
  const auto px = PixelCoordinate(x, mode.dmPosition.x, mode.dmPelsWidth);
  const auto py = PixelCoordinate(y, mode.dmPosition.y, mode.dmPelsHeight);
  return px && py && SetPhysicalCursorPos(*px, *py);
}

template <typename T>
const T* Field(const EncodableMap* arguments, const char* name) {
  if (!arguments) {
    return nullptr;
  }
  const auto entry = arguments->find(EncodableValue(name));
  return entry == arguments->end() ? nullptr : std::get_if<T>(&entry->second);
}

std::optional<std::int64_t> IntegerField(const EncodableMap* arguments,
                                        const char* name) {
  if (const auto* value = Field<std::int32_t>(arguments, name)) {
    return *value;
  }
  if (const auto* value = Field<std::int64_t>(arguments, name)) {
    return *value;
  }
  return std::nullopt;
}

void InputResult(bool success, MethodResult<EncodableValue>& result) {
  if (success) {
    result.Success();
  } else {
    result.Error("windows_input", "Windows rejected the input command");
  }
}

void InvalidArguments(MethodResult<EncodableValue>& result) {
  result.Error("invalid_arguments", "Invalid Windows command parameters");
}

constexpr std::size_t kMaxTrustBytes = 1024 * 1024;
constexpr std::size_t kMaxProtectedTrustBytes = kMaxTrustBytes + 64 * 1024;
constexpr std::size_t kMaxTrustScopeBytes = 256;

struct TrustOutput {
  DATA_BLOB blob{};

  ~TrustOutput() {
    if (blob.pbData) {
      SecureZeroMemory(blob.pbData, blob.cbData);
      LocalFree(blob.pbData);
    }
  }
};

void HandleTrustState(bool protect, const EncodableMap* arguments,
                      MethodResult<EncodableValue>& result) {
  const auto* scope = Field<std::string>(arguments, "scope");
  const auto* data = Field<std::vector<std::uint8_t>>(arguments, "data");
  const std::size_t input_limit =
      protect ? kMaxTrustBytes : kMaxProtectedTrustBytes;
  if (!scope || scope->empty() || scope->size() > kMaxTrustScopeBytes ||
      !data || data->empty() || data->size() > input_limit) {
    return InvalidArguments(result);
  }

  std::string entropy = "Punk Stream Hopper trust:";
  entropy += *scope;
  DATA_BLOB input{
      static_cast<DWORD>(data->size()),
      const_cast<BYTE*>(data->data()),
  };
  DATA_BLOB binding{
      static_cast<DWORD>(entropy.size()),
      reinterpret_cast<BYTE*>(entropy.data()),
  };
  TrustOutput output;
  const BOOL success = protect
      ? CryptProtectData(&input, nullptr, &binding, nullptr, nullptr,
                         CRYPTPROTECT_UI_FORBIDDEN, &output.blob)
      : CryptUnprotectData(&input, nullptr, &binding, nullptr, nullptr,
                           CRYPTPROTECT_UI_FORBIDDEN, &output.blob);
  const std::size_t output_limit =
      protect ? kMaxProtectedTrustBytes : kMaxTrustBytes;
  if (!success || !output.blob.pbData || !output.blob.cbData ||
      output.blob.cbData > output_limit) {
    result.Error("windows_trust_protection",
                 "Windows could not access the trust store");
    return;
  }
  result.Success(EncodableValue(std::vector<std::uint8_t>(
      output.blob.pbData, output.blob.pbData + output.blob.cbData)));
}

void DisplayChanged(MethodResult<EncodableValue>& result) {
  result.Error("windows_display_changed", "Primary Windows display changed");
}

// Delivers encoded access units on the Flutter platform thread. Pending frames
// are bounded so a blocked window cannot accumulate seconds of video.
class CaptureChannel final : public flutter::Plugin {
 public:
  explicit CaptureChannel(flutter::PluginRegistrarWindows* registrar)
      : registrar_(registrar),
        commands_(registrar->messenger(), "punk_stream_hopper/windows/hevc_capture",
                  &flutter::StandardMethodCodec::GetInstance()),
        frames_(registrar->messenger(), "punk_stream_hopper/windows/hevc_frames",
                &flutter::StandardMethodCodec::GetInstance()) {
    delegate_ = registrar->RegisterTopLevelWindowProcDelegate(
        [this](HWND, UINT message, WPARAM, LPARAM) -> std::optional<LRESULT> {
          if (message != kCaptureUpdate) return std::nullopt;
          Drain();
          return 0;
        });
    frames_.SetStreamHandler(
        std::make_unique<flutter::StreamHandlerFunctions<EncodableValue>>(
            [this](const EncodableValue*, std::unique_ptr<Sink>&& sink) {
              sink_ = std::move(sink);
              return nullptr;
            },
            [this](const EncodableValue*) {
              Stop();
              sink_.reset();
              return nullptr;
            }));
    commands_.SetMethodCallHandler(
        [this](const MethodCall<EncodableValue>& call,
               std::unique_ptr<MethodResult<EncodableValue>> result) {
          const auto& name = call.method_name();
          if (name == "nativeHevcClockUs") {
            result->Success(EncodableValue(CaptureClockUs()));
          } else if (name == "stopNativeHevcCapture") {
            Stop();
            result->Success();
          } else if (name == "requestNativeHevcKeyframe") {
            key_frame_ = true;
            result->Success();
          } else if (name == "supportsNativeHevcCapture" ||
                     name == "startNativeHevcCapture") {
            const auto* args = call.arguments()
                                   ? std::get_if<EncodableMap>(call.arguments())
                                   : nullptr;
            Start(args, name == "supportsNativeHevcCapture", std::move(result));
          } else {
            result->NotImplemented();
          }
        });
  }

  ~CaptureChannel() override {
    Stop();
    registrar_->UnregisterTopLevelWindowProcDelegate(delegate_);
    commands_.SetMethodCallHandler(nullptr);
    frames_.SetStreamHandler(nullptr);
  }

 private:
  using Sink = flutter::EventSink<EncodableValue>;
  static constexpr UINT kCaptureUpdate = WM_APP + 0x410;

  void Start(const EncodableMap* args, bool probe,
             std::unique_ptr<MethodResult<EncodableValue>> result) {
    auto* view = registrar_->GetView();
    const HWND window =
        view ? GetAncestor(view->GetNativeWindow(), GA_ROOT) : nullptr;
    if (!window || worker_.joinable() || (!probe && !sink_)) {
      if (probe) return result->Success(EncodableValue(false));
      return result->Error("capture_unavailable", "HEVC capture unavailable");
    }
    const auto* source = Field<std::string>(args, "sourceId");
    if (!probe && (!source || source->empty())) return InvalidArguments(*result);
    const auto number = [args](const char* name, unsigned fallback) {
      const auto value = IntegerField(args, name).value_or(fallback);
      return value > 0 && value <= INT32_MAX ? static_cast<unsigned>(value) : 0u;
    };
    const CaptureProfile profile{
        source ? *source : "", number("width", probe ? 1920 : 0),
        number("height", probe ? 1080 : 0), number("fps", probe ? 120 : 0),
        number("bitrate", probe ? 40000000 : 0)};
    pending_ = std::move(result);
    probing_ = probe;
    stop_ = false;
    key_frame_ = false;
    waiting_for_key_ = true;
    worker_ = std::thread([this, profile, probe, window] {
      const bool ready = RunHevcCapture(
          profile, probe, stop_, key_frame_,
          [this, window](EncodedFrame frame) {
            std::lock_guard<std::mutex> guard(mutex_);
            if (queue_.size() >= 4) {
              queue_.clear();
              waiting_for_key_ = true;
              key_frame_ = true;
            }
            if (waiting_for_key_ && !frame.key_frame) return;
            waiting_for_key_ = false;
            queue_.push_back(std::move(frame));
            if (queue_.size() == 1) PostMessageW(window, kCaptureUpdate, 0, 0);
          });
      std::lock_guard<std::mutex> guard(mutex_);
      completed_ = ready;
      PostMessageW(window, kCaptureUpdate, 0, 0);
    });
  }

  void Drain() {
    std::deque<EncodedFrame> frames;
    std::optional<bool> completed;
    {
      std::lock_guard<std::mutex> guard(mutex_);
      frames.swap(queue_);
      completed.swap(completed_);
    }
    if (completed) {
      worker_.join();
      if (probing_) {
        pending_->Success(EncodableValue(*completed));
      } else if (pending_) {
        pending_->Error("capture_start", "Could not start Windows HEVC capture");
      } else if (sink_) {
        sink_->Error("capture_stopped", "Windows HEVC capture stopped");
      }
      pending_.reset();
      return;
    }
    for (auto& frame : frames) {
      if (pending_) {
        pending_->Success();
        pending_.reset();
      }
      EncodableMap payload;
      payload.emplace(EncodableValue("data"), EncodableValue(std::move(frame.bytes)));
      payload.emplace(EncodableValue("timestampUs"), EncodableValue(frame.timestamp_us));
      payload.emplace(EncodableValue("keyFrame"), EncodableValue(frame.key_frame));
      sink_->Success(EncodableValue(std::move(payload)));
    }
  }

  void Stop() {
    stop_ = true;
    if (worker_.joinable()) worker_.join();
    if (pending_) {
      if (probing_) {
        pending_->Success(EncodableValue(false));
      } else {
        pending_->Error("capture_cancelled", "HEVC capture cancelled");
      }
      pending_.reset();
    }
    queue_.clear();
    completed_.reset();
  }

  flutter::PluginRegistrarWindows* registrar_;
  MethodChannel<EncodableValue> commands_;
  flutter::EventChannel<EncodableValue> frames_;
  int delegate_;
  std::unique_ptr<Sink> sink_;
  std::unique_ptr<MethodResult<EncodableValue>> pending_;
  bool probing_ = false;
  bool waiting_for_key_ = true;
  std::thread worker_;
  std::atomic<bool> stop_{false};
  std::atomic<bool> key_frame_{false};
  std::mutex mutex_;
  std::deque<EncodedFrame> queue_;
  std::optional<bool> completed_;
};

class DesktopControls final : public flutter::Plugin {
 public:
  explicit DesktopControls(flutter::PluginRegistrarWindows* registrar)
      : registrar_(registrar),
        channel_(registrar->messenger(), "punk_stream_hopper/windows",
                 &flutter::StandardMethodCodec::GetInstance()) {
    channel_.SetMethodCallHandler(
        [this](const MethodCall<EncodableValue>& call,
               std::unique_ptr<MethodResult<EncodableValue>> result) {
          if (call.method_name() == "pushNativeHevcFrame") {
            const auto* arguments = call.arguments()
                                        ? std::get_if<EncodableMap>(call.arguments())
                                        : nullptr;
            HandleNativeHevcPush(arguments, std::move(result));
            return;
          }
          Handle(call, *result);
        });
  }

  ~DesktopControls() override {
    channel_.SetMethodCallHandler(nullptr);
    while (!native_decoders_.empty()) {
      CloseNativeHevc(native_decoders_.begin()->first);
    }
  }

 private:
  struct DecoderTexture {
    std::unique_ptr<NativeHevcDecoder> decoder;
    std::unique_ptr<flutter::TextureVariant> texture;
  };

  void Handle(const MethodCall<EncodableValue>& call,
              MethodResult<EncodableValue>& result) {
    const auto* arguments = call.arguments()
                                ? std::get_if<EncodableMap>(call.arguments())
                                : nullptr;
    const auto& method = call.method_name();
    if (method == "protectTrustState" || method == "unprotectTrustState") {
      HandleTrustState(method == "protectTrustState", arguments, result);
    } else if (method == "createNativeHevcDecoder") {
      HandleNativeHevcCreate(arguments, result);
    } else if (method == "takeNativeHevcTrace") {
      const auto texture_id = IntegerField(arguments, "textureId");
      if (!texture_id) return InvalidArguments(result);
      const auto found = native_decoders_.find(*texture_id);
      if (found == native_decoders_.end()) return InvalidArguments(result);
      result.Success(EncodableValue(found->second->decoder->TakeTrace()));
    } else if (method == "closeNativeHevcDecoder") {
      const auto texture_id = IntegerField(arguments, "textureId");
      if (!texture_id) return InvalidArguments(result);
      CloseNativeHevc(*texture_id);
      result.Success();
    } else if (method == "move" || method == "button") {
      HandlePointer(method, arguments, result);
    } else if (method == "scroll") {
      const auto* dx = Field<double>(arguments, "dx");
      const auto* dy = Field<double>(arguments, "dy");
      const auto horizontal = dx ? WheelDelta(*dx) : std::nullopt;
      const auto vertical = dy ? WheelDelta(*dy) : std::nullopt;
      if (!horizontal || !vertical) {
        return InvalidArguments(result);
      }
      if (input_.HasInputTarget() && !CheckTarget(ReadPrimaryDisplay(), result)) {
        return;
      }
      InputResult(input_.Scroll(*horizontal, *vertical), result);
    } else if (method == "key") {
      const auto code = IntegerField(arguments, "code");
      const auto* pressed = Field<bool>(arguments, "pressed");
      if (!code || !IsKeyboardScanCode(*code) || !pressed) {
        return InvalidArguments(result);
      }
      if (input_.HasInputTarget() && !CheckTarget(ReadPrimaryDisplay(), result)) {
        return;
      }
      InputResult(input_.SetKey(static_cast<std::uint32_t>(*code), *pressed), result);
    } else if (method == "releaseAll") {
      InputResult(input_.ReleaseAll(), result);
    } else if (method == "pinInputTarget") {
      HandlePinTarget(arguments, result);
    } else if (method == "clearInputTarget") {
      InputResult(input_.ClearInputTarget(), result);
    } else if (method == "setFullscreen") {
      const auto* enabled = Field<bool>(arguments, "enabled");
      if (!enabled) {
        return InvalidArguments(result);
      }
      auto* view = registrar_->GetView();
      const HWND window = view ? GetAncestor(view->GetNativeWindow(), GA_ROOT)
                               : nullptr;
      if (fullscreen_.SetFullscreen(window, *enabled)) {
        result.Success();
      } else {
        result.Error("windows_fullscreen", "Could not change window mode on Windows");
      }
    } else if (method == "primaryDisplay") {
      HandlePrimaryDisplay(result);
    } else if (method == "viewerDisplay") {
      HandleViewerDisplay(result);
    } else {
      result.NotImplemented();
    }
  }

  void HandleNativeHevcCreate(const EncodableMap* arguments,
                             MethodResult<EncodableValue>& result) {
    const auto width = IntegerField(arguments, "width");
    const auto height = IntegerField(arguments, "height");
    const auto fps = IntegerField(arguments, "fps");
    if (!width || *width < 2 || *width > 7680 || *width % 2 != 0 ||
        !height || *height < 2 || *height > 7680 || *height % 2 != 0 ||
        *width * *height > 3840 * 2160 || !fps || *fps < 1 || *fps > 240) {
      return InvalidArguments(result);
    }
    Microsoft::WRL::ComPtr<IDXGIAdapter> adapter;
    if (!registrar_->GetGraphicsAdapter(adapter.GetAddressOf())) {
      result.Error("windows_native_hevc", "Flutter has no DXGI graphics adapter");
      return;
    }
    std::string error;
    auto decoder = NativeHevcDecoder::Create(
        adapter.Get(), static_cast<std::uint32_t>(*width),
        static_cast<std::uint32_t>(*height), static_cast<std::uint32_t>(*fps),
        error);
    if (!decoder) {
      result.Error("windows_native_hevc", error);
      return;
    }
    auto lease = std::make_shared<DecoderTexture>();
    lease->decoder = std::move(decoder);
    lease->texture = std::make_unique<flutter::TextureVariant>(
        flutter::GpuSurfaceTexture(
            kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle,
            [decoder = lease->decoder.get()](std::size_t, std::size_t) {
              return decoder->ReadTexture();
            }));
    auto* textures = registrar_->texture_registrar();
    const auto texture_id = textures->RegisterTexture(lease->texture.get());
    if (texture_id == -1) {
      result.Error("windows_native_hevc", "Flutter rejected the shared GPU texture");
      return;
    }
    lease->decoder->SetFrameAvailable([textures, texture_id] {
      textures->MarkTextureFrameAvailable(texture_id);
    });
    native_decoders_.emplace(texture_id, std::move(lease));
    result.Success(EncodableValue(texture_id));
  }

  void HandleNativeHevcPush(
      const EncodableMap* arguments,
      std::unique_ptr<MethodResult<EncodableValue>> result) {
    const auto texture_id = IntegerField(arguments, "textureId");
    const auto timestamp = IntegerField(arguments, "timestampUs");
    const auto* key_frame = Field<bool>(arguments, "keyFrame");
    const auto* bytes = Field<std::vector<std::uint8_t>>(arguments, "data");
    if (!texture_id || !timestamp || !key_frame || !bytes || bytes->empty() ||
        bytes->size() > NativeHevcDecoder::kMaxAccessUnitBytes) {
      return InvalidArguments(*result);
    }
    const auto found = native_decoders_.find(*texture_id);
    if (found == native_decoders_.end()) {
      result->Error("windows_native_hevc", "Native HEVC decoder is closed");
      return;
    }
    auto completion = std::shared_ptr<MethodResult<EncodableValue>>(std::move(result));
    found->second->decoder->Push(
        *bytes, *timestamp, *key_frame,
        [completion = std::move(completion)](NativeHevcDecoder::Status status,
                                              const std::string& error) {
          using Status = NativeHevcDecoder::Status;
          switch (status) {
            case Status::kReady:
            case Status::kBuffered:
              completion->Success(EncodableValue(status == Status::kReady));
              break;
            case Status::kBusy:
              completion->Error("windows_native_hevc_busy",
                                "Native HEVC queue overflow; send a key frame");
              break;
            case Status::kNeedKeyFrame:
              completion->Error("windows_native_hevc_keyframe",
                                "Native HEVC decoder needs a key frame");
              break;
            case Status::kClosed:
              completion->Error("windows_native_hevc", "Native HEVC decoder is closed");
              break;
            case Status::kFailed:
              completion->Error("windows_native_hevc", error);
              break;
          }
        }, IntegerField(arguments, "traceSequence").value_or(0));
  }

  void CloseNativeHevc(std::int64_t texture_id) {
    const auto found = native_decoders_.find(texture_id);
    if (found == native_decoders_.end()) return;
    auto lease = std::move(found->second);
    native_decoders_.erase(found);
    lease->decoder->Close();
    registrar_->texture_registrar()->UnregisterTexture(
        texture_id, [lease = std::move(lease)] {});
  }

  void HandlePointer(const std::string& method, const EncodableMap* arguments,
                     MethodResult<EncodableValue>& result) {
    const auto* x = Field<double>(arguments, "x");
    const auto* y = Field<double>(arguments, "y");
    if (!x || !y || !std::isfinite(*x) || !std::isfinite(*y)) {
      return InvalidArguments(result);
    }
    const auto display = ReadPrimaryDisplay();
    if (input_.HasInputTarget() && !CheckTarget(display, result)) {
      return;
    }
    if (method == "move") {
      return InputResult(MoveCursor(display, *x, *y), result);
    }
    const auto mask = IntegerField(arguments, "button");
    const auto* pressed = Field<bool>(arguments, "pressed");
    const auto button = mask ? MouseButtonIndex(*mask) : std::nullopt;
    if (!button || !pressed) {
      return InvalidArguments(result);
    }
    const bool moved = MoveCursor(display, *x, *y);
    // Held input must be released even if display geometry has changed.
    const bool changed = (!*pressed || moved) && input_.SetButton(*button, *pressed);
    InputResult(moved && changed, result);
  }

  bool CheckTarget(const std::optional<DisplayMode>& display,
                   MethodResult<EncodableValue>& result) {
    if (input_.CheckInputTarget(DescribeDisplay(display))) {
      return true;
    }
    DisplayChanged(result);
    return false;
  }

  void HandlePinTarget(const EncodableMap* arguments,
                       MethodResult<EncodableValue>& result) {
    const auto* name = Field<std::string>(arguments, "deviceName");
    const auto index = IntegerField(arguments, "sourceIndex");
    const auto width = IntegerField(arguments, "width");
    const auto height = IntegerField(arguments, "height");
    if (!name || name->empty() || !index || *index < 0 || *index > INT32_MAX ||
        !width || *width <= 0 || *width > INT32_MAX ||
        !height || *height <= 0 || *height > INT32_MAX) {
      return InvalidArguments(result);
    }
    const DisplayIdentity identity{
        *name, static_cast<std::int32_t>(*index),
        static_cast<std::int32_t>(*width), static_cast<std::int32_t>(*height),
    };
    const auto current = DescribeDisplay(ReadPrimaryDisplay());
    if (!current || !input_.PinInputTarget(identity, *current)) {
      return DisplayChanged(result);
    }
    result.Success();
  }

  void HandleViewerDisplay(MethodResult<EncodableValue>& result) {
    auto* view = registrar_->GetView();
    const HWND window = view ? GetAncestor(view->GetNativeWindow(), GA_ROOT)
                             : nullptr;
    const auto display = ReadDisplay(
        window ? MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST) : nullptr);
    if (!display) {
      result.Success();
      return;
    }
    const auto& mode = display->mode;
    result.Success(EncodableValue(EncodableMap{
        {EncodableValue("width"),
         EncodableValue(static_cast<std::int32_t>(mode.dmPelsWidth))},
        {EncodableValue("height"),
         EncodableValue(static_cast<std::int32_t>(mode.dmPelsHeight))},
        {EncodableValue("refreshRate"),
         EncodableValue(static_cast<std::int32_t>(mode.dmDisplayFrequency))},
    }));
  }

  static void HandlePrimaryDisplay(MethodResult<EncodableValue>& result) {
    if (const auto display = DescribeDisplay(ReadPrimaryDisplay())) {
      const auto& identity = display->identity;
      result.Success(EncodableValue(EncodableMap{
          {EncodableValue("deviceName"), EncodableValue(identity.device_name)},
          {EncodableValue("width"), EncodableValue(identity.width)},
          {EncodableValue("height"), EncodableValue(identity.height)},
          {EncodableValue("sourceIndex"), EncodableValue(identity.source_index)},
      }));
      return;
    }
    result.Error("windows_display", "Primary Windows display unavailable");
  }

  flutter::PluginRegistrarWindows* registrar_;
  MethodChannel<EncodableValue> channel_;
  DesktopInput input_;
  FullscreenWindow fullscreen_;
  std::map<std::int64_t, std::shared_ptr<DecoderTexture>> native_decoders_;
};

}  // namespace

void RegisterDesktopControls(flutter::PluginRegistry* registry) {
  auto* registrar =
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(
              registry->GetRegistrarForPlugin("PSHDesktopControls"));
  registrar->AddPlugin(std::make_unique<DesktopControls>(registrar));
  registrar->AddPlugin(std::make_unique<SystemKeys>(registrar));
  registrar->AddPlugin(std::make_unique<CaptureChannel>(registrar));
}

}  // namespace psh
