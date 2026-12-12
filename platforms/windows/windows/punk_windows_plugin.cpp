#include "include/punk_windows/punk_windows_plugin.h"

#include <windows.h>
#include <dpapi.h>
#include <dxgi.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <wrl/client.h>

#include <cmath>
#include <cstdint>
#include <cwchar>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "desktop_input.h"
#include "fullscreen_window.h"
#include "input_mapping.h"
#include "native_hevc_decoder.h"

namespace punk_windows {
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
    result.Error("windows_input", "Windows отклонила команду ввода");
  }
}

void InvalidArguments(MethodResult<EncodableValue>& result) {
  result.Error("invalid_arguments", "Некорректные параметры команды Windows");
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
                 "Windows не смогла обработать хранилище доверия");
    return;
  }
  result.Success(EncodableValue(std::vector<std::uint8_t>(
      output.blob.pbData, output.blob.pbData + output.blob.cbData)));
}

void DisplayChanged(MethodResult<EncodableValue>& result) {
  result.Error("windows_display_changed", "Основной дисплей Windows изменился");
}

class PunkWindowsPlugin : public flutter::Plugin {
 public:
  explicit PunkWindowsPlugin(flutter::PluginRegistrarWindows* registrar)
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

  ~PunkWindowsPlugin() override {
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
      const auto usage = IntegerField(arguments, "usbHidUsage");
      const auto* pressed = Field<bool>(arguments, "pressed");
      if (!usage || *usage < 0 || *usage > UINT32_MAX || !pressed) {
        return InvalidArguments(result);
      }
      if (input_.HasInputTarget() && !CheckTarget(ReadPrimaryDisplay(), result)) {
        return;
      }
      InputResult(input_.SetKey(ScanCodeForHidUsage(*usage), *pressed), result);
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
        result.Error("windows_fullscreen", "Не удалось изменить режим окна Windows");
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
        *width * *height > 3840 * 2160 || !fps || *fps < 1 || *fps > 120) {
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
    // Отпускание должно выполниться даже при смене геометрии дисплея.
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
    result.Error("windows_display", "Основной дисплей Windows недоступен");
  }

  flutter::PluginRegistrarWindows* registrar_;
  MethodChannel<EncodableValue> channel_;
  DesktopInput input_;
  FullscreenWindow fullscreen_;
  std::map<std::int64_t, std::shared_ptr<DecoderTexture>> native_decoders_;
};

}  // namespace
}  // namespace punk_windows

void PunkWindowsPluginRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  auto* windows_registrar =
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar);
  windows_registrar->AddPlugin(
      std::make_unique<punk_windows::PunkWindowsPlugin>(windows_registrar));
}
