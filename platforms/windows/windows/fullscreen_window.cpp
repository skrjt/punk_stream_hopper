#include "fullscreen_window.h"

namespace punk_windows {
namespace {

bool SetWindowStyle(HWND window, int index, LONG_PTR style) {
  SetLastError(ERROR_SUCCESS);
  return SetWindowLongPtrW(window, index, style) != 0 ||
         GetLastError() == ERROR_SUCCESS;
}

constexpr UINT kFrameChange = SWP_FRAMECHANGED | SWP_NOOWNERZORDER |
                              SWP_NOZORDER | SWP_NOACTIVATE;
constexpr LONG_PTR kWindowState = WS_MINIMIZE | WS_MAXIMIZE;
constexpr LONG_PTR kExtendedFrame =
    WS_EX_WINDOWEDGE | WS_EX_CLIENTEDGE | WS_EX_DLGMODALFRAME | WS_EX_STATICEDGE;

}  // namespace

bool FullscreenWindow::SetFullscreen(HWND window, bool enabled) {
  if (enabled == saved_window_.has_value()) {
    return true;
  }
  if (!IsWindow(window)) {
    return false;
  }
  if (!enabled) {
    if (!Restore(window, *saved_window_)) {
      return false;
    }
    saved_window_.reset();
    return true;
  }

  SavedWindow saved{};
  saved.placement.length = sizeof(WINDOWPLACEMENT);
  MONITORINFO monitor{};
  monitor.cbSize = sizeof(MONITORINFO);
  if (!GetWindowPlacement(window, &saved.placement) ||
      !GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                       &monitor)) {
    return false;
  }
  saved.style = GetWindowLongPtrW(window, GWL_STYLE);
  saved.extended_style = GetWindowLongPtrW(window, GWL_EXSTYLE);

  if (IsZoomed(window) || IsIconic(window)) {
    ShowWindow(window, SW_RESTORE);
  }
  const RECT& rect = monitor.rcMonitor;
  if (!SetWindowStyle(window, GWL_STYLE,
                      saved.style & ~(WS_OVERLAPPEDWINDOW | kWindowState)) ||
      !SetWindowStyle(window, GWL_EXSTYLE,
                      saved.extended_style & ~kExtendedFrame) ||
      !SetWindowPos(window, nullptr, rect.left, rect.top,
                    rect.right - rect.left, rect.bottom - rect.top,
                    kFrameChange)) {
    Restore(window, saved);
    return false;
  }
  saved_window_ = saved;
  return true;
}

bool FullscreenWindow::Restore(HWND window, const SavedWindow& saved) {
  bool restored = SetWindowStyle(window, GWL_STYLE, saved.style & ~kWindowState);
  restored &= SetWindowStyle(window, GWL_EXSTYLE, saved.extended_style);
  restored &= SetWindowPlacement(window, &saved.placement) != FALSE;
  restored &= SetWindowPos(window, nullptr, 0, 0, 0, 0,
                           kFrameChange | SWP_NOMOVE | SWP_NOSIZE) != FALSE;
  return restored;
}

}  // namespace punk_windows
