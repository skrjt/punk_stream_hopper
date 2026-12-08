#include "include/punk_windows/punk_windows_plugin.h"

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <cmath>
#include <cwchar>
#include <memory>
#include <optional>
#include <string>

#include "desktop_input.h"
#include "fullscreen_window.h"
#include "input_mapping.h"

namespace punk_windows {
namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;
using flutter::MethodCall;
using flutter::MethodChannel;
using flutter::MethodResult;

struct PrimaryDisplay {
  MONITORINFOEXW info{};
  DEVMODEW mode{};
};

std::optional<PrimaryDisplay> ReadPrimaryDisplay() {
  const HMONITOR primary = MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
  PrimaryDisplay display;
  display.info.cbSize = sizeof(display.info);
  display.mode.dmSize = sizeof(display.mode);
  if (!GetMonitorInfoW(primary, reinterpret_cast<MONITORINFO*>(&display.info)) ||
      (display.info.dwFlags & MONITORINFOF_PRIMARY) == 0 ||
      !EnumDisplaySettingsW(display.info.szDevice, ENUM_CURRENT_SETTINGS,
                            &display.mode) ||
      display.mode.dmPelsWidth == 0 || display.mode.dmPelsHeight == 0) {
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
    const std::optional<PrimaryDisplay>& display) {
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

bool MoveCursor(const std::optional<PrimaryDisplay>& display, double x, double y) {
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
          Handle(call, *result);
        });
  }

  ~PunkWindowsPlugin() override { channel_.SetMethodCallHandler(nullptr); }

 private:
  void Handle(const MethodCall<EncodableValue>& call,
              MethodResult<EncodableValue>& result) {
    const auto* arguments = call.arguments()
                                ? std::get_if<EncodableMap>(call.arguments())
                                : nullptr;
    const auto& method = call.method_name();
    if (method == "move" || method == "button") {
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
    } else {
      result.NotImplemented();
    }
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

  bool CheckTarget(const std::optional<PrimaryDisplay>& display,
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
