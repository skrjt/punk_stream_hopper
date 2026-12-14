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
  psh::FullscreenWindow fullscreen;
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
                      "Repeated full-screen entry");
  RECT current_rect{};
  GetWindowRect(window, &current_rect);
  passed &= Check(EqualRect(&current_rect, &monitor.rcMonitor) &&
                      (GetWindowLongPtrW(window, GWL_STYLE) &
                       WS_OVERLAPPEDWINDOW) == 0,
                  "Borderless window covers the monitor");

  passed &= Check(fullscreen.SetFullscreen(window, false) &&
                      fullscreen.SetFullscreen(window, false),
                  "Repeated full-screen exit");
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
                  "Original position and borders restored");
  return passed;
}

bool TestFullscreen() {
  const HWND window =
      CreateWindowExW(WS_EX_CLIENTEDGE, L"STATIC", L"Fullscreen test",
                      WS_OVERLAPPEDWINDOW, 60, 60, 320, 200, nullptr, nullptr,
                      GetModuleHandleW(nullptr), nullptr);
  if (!Check(window != nullptr, "Test window created")) {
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
  // Keep the test window on a separate desktop without switching desktops.
  const HDESK original = GetThreadDesktop(GetCurrentThreadId());
  const HDESK isolated = CreateDesktopW(L"PSHFullscreenTest", nullptr,
                                        nullptr, 0, GENERIC_ALL, nullptr);
  if (!Check(isolated != nullptr, "Test desktop created")) {
    return 1;
  }
  const bool attached = SetThreadDesktop(isolated) != FALSE;
  bool passed = Check(attached, "Thread switched to test desktop");
  if (attached) {
    passed &= TestFullscreen();
    passed &= Check(SetThreadDesktop(original) != FALSE,
                    "Thread restored original desktop");
  }
  passed &= Check(CloseDesktop(isolated) != FALSE, "Test desktop closed");
  return passed ? 0 : 1;
}
