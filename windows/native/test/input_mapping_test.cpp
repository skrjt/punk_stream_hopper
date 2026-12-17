#include "input_mapping.h"

#include <iostream>
#include <limits>

namespace {

bool Check(bool condition, const char* message) {
  if (!condition) {
    std::cerr << message << '\n';
  }
  return condition;
}

}  // namespace

int main() {
  using psh::MouseButtonIndex;
  using psh::PixelCoordinate;
  using psh::WheelDelta;

  bool passed = true;
  passed &= Check(PixelCoordinate(0, -1920, 1920) == -1920,
                  "Left boundary of a monitor with negative offset");
  passed &= Check(PixelCoordinate(1, -1920, 1920) == -1,
                  "Last pixel before the adjacent monitor");
  passed &= Check(PixelCoordinate(0.5, 1440, 1080) == 1980,
                  "Center of an offset monitor");
  passed &= Check(PixelCoordinate(-0.2, 0, 10) == 0 &&
                      PixelCoordinate(1.2, 0, 10) == 9,
                  "Clamps coordinates to monitor pixels");
  passed &= Check(!PixelCoordinate(0, 0, 0) &&
                      !PixelCoordinate(std::numeric_limits<double>::quiet_NaN(), 0, 10),
                  "Rejects invalid geometry and coordinates");
  passed &= Check(psh::IsKeyboardScanCode(0x1e) &&
                      psh::IsKeyboardScanCode(0xe05b) &&
                      psh::IsKeyboardScanCode(psh::kPauseScanCode),
                  "Accepts ordinary, extended and Pause scan codes");
  passed &= Check(!psh::IsKeyboardScanCode(-1) &&
                      !psh::IsKeyboardScanCode(0) &&
                      !psh::IsKeyboardScanCode(0xe000) &&
                      !psh::IsKeyboardScanCode(0x000700e3) &&
                      !psh::IsKeyboardScanCode(0x10000e05b),
                  "Rejects invalid scan codes without truncating them");
  passed &= Check(MouseButtonIndex(1) == 0 && MouseButtonIndex(2) == 1 &&
                      MouseButtonIndex(4) == 2 && MouseButtonIndex(8) == 3 &&
                      MouseButtonIndex(16) == 4 && !MouseButtonIndex(3) &&
                      !MouseButtonIndex(0),
                  "Maps distinct Flutter buttons");
  passed &= Check(WheelDelta(100) == 120 && WheelDelta(-100) == -120 &&
                      WheelDelta(25) == 30 && WheelDelta(0) == 0,
                  "Preserves scroll direction and small increments");
  passed &= Check(WheelDelta(1e80) == 1200 &&
                      !WheelDelta(std::numeric_limits<double>::infinity()),
                  "Clamps excessive scrolling and rejects infinity");
  return passed ? 0 : 1;
}
