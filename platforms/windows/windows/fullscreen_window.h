#ifndef PUNK_WINDOWS_FULLSCREEN_WINDOW_H_
#define PUNK_WINDOWS_FULLSCREEN_WINDOW_H_

#include <windows.h>

#include <optional>

namespace punk_windows {

class FullscreenWindow {
 public:
  bool SetFullscreen(HWND window, bool enabled);

 private:
  struct SavedWindow {
    WINDOWPLACEMENT placement;
    LONG_PTR style;
    LONG_PTR extended_style;
  };

  static bool Restore(HWND window, const SavedWindow& saved);

  std::optional<SavedWindow> saved_window_;
};

}  // namespace punk_windows

#endif
