#include "fullscreen_window.h"

#include <iostream>

namespace {

bool Check(bool condition, const char* message) {
  if (!condition) {
    std::cerr << message << '\n';
  }
  return condition;
}

bool RestoresWindow(HWND window) {
  punk_windows::FullscreenWindow fullscreen;
  MONITORINFO monitor{};
  monitor.cbSize = sizeof(monitor);
  if (!GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                       &monitor)) {
    return false;
  }
  const LONG_PTR normal_style = GetWindowLongPtrW(window, GWL_STYLE);
  const LONG_PTR normal_extended_style = GetWindowLongPtrW(window, GWL_EXSTYLE);
  WINDOWPLACEMENT normal_placement{};
  normal_placement.length = sizeof(normal_placement);
  GetWindowPlacement(window, &normal_placement);

  bool passed = Check(fullscreen.SetFullscreen(window, true) &&
                          fullscreen.SetFullscreen(window, true),
                      "Повторное включение полноэкранного режима");
  RECT current_rect{};
  GetWindowRect(window, &current_rect);
  passed &= Check(EqualRect(&current_rect, &monitor.rcMonitor) &&
                      (GetWindowLongPtrW(window, GWL_STYLE) &
                       WS_OVERLAPPEDWINDOW) == 0,
                  "Окно без рамки заполняет монитор");

  passed &= Check(fullscreen.SetFullscreen(window, false) &&
                      fullscreen.SetFullscreen(window, false),
                  "Повторное выключение полноэкранного режима");
  WINDOWPLACEMENT restored_placement{};
  restored_placement.length = sizeof(restored_placement);
  GetWindowPlacement(window, &restored_placement);
  const auto restored_style = GetWindowLongPtrW(window, GWL_STYLE);
  const auto restored_extended_style = GetWindowLongPtrW(window, GWL_EXSTYLE);
  passed &= Check((restored_style & ~WS_VISIBLE) ==
                      (normal_style & ~WS_VISIBLE) &&
                      restored_extended_style == normal_extended_style &&
                      EqualRect(&restored_placement.rcNormalPosition,
                                &normal_placement.rcNormalPosition) &&
                      restored_placement.showCmd == normal_placement.showCmd,
                  "Исходное расположение и рамка восстанавливаются");
  return passed;
}

bool TestFullscreen() {
  const HWND window =
      CreateWindowExW(WS_EX_CLIENTEDGE, L"STATIC", L"Fullscreen test",
                      WS_OVERLAPPEDWINDOW, 60, 60, 320, 200, nullptr, nullptr,
                      GetModuleHandleW(nullptr), nullptr);
  if (!Check(window != nullptr, "Тестовое окно создано")) {
    return false;
  }
  ShowWindow(window, SW_SHOWNOACTIVATE);
  bool passed = RestoresWindow(window);
  ShowWindow(window, SW_SHOWMAXIMIZED);
  passed &= RestoresWindow(window);
  DestroyWindow(window);
  return passed;
}

}  // namespace

int main() {
  // Тестовое окно открывается на отдельном рабочем столе без переключения на него.
  const HDESK original = GetThreadDesktop(GetCurrentThreadId());
  const HDESK isolated = CreateDesktopW(L"PunkWindowsFullscreenTest", nullptr,
                                        nullptr, 0, GENERIC_ALL, nullptr);
  if (!Check(isolated != nullptr, "Тестовый рабочий стол создан")) {
    return 1;
  }
  const bool attached = SetThreadDesktop(isolated) != FALSE;
  bool passed = Check(attached, "Поток использует тестовый рабочий стол");
  if (attached) {
    passed &= TestFullscreen();
    passed &= Check(SetThreadDesktop(original) != FALSE,
                    "Поток вернулся на исходный рабочий стол");
  }
  passed &= Check(CloseDesktop(isolated) != FALSE, "Тестовый рабочий стол закрыт");
  return passed ? 0 : 1;
}
