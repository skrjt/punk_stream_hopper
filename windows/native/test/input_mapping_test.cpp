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
  using psh::ScanCodeForHidUsage;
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
  passed &= Check(ScanCodeForHidUsage(0x00070004) == 0x001e &&
                      ScanCodeForHidUsage(0x0007001d) == 0x002c,
                  "Maps A and Z by physical position");
  passed &= Check(ScanCodeForHidUsage(0x0007004f) == 0xe04d &&
                      ScanCodeForHidUsage(0x00070058) == 0xe01c &&
                      ScanCodeForHidUsage(0x00070048) == 0xe11d45,
                  "Preserves extended codes for arrow, keypad Enter and Pause");
  passed &= Check(ScanCodeForHidUsage(0x000700e0) == 0x001d &&
                      ScanCodeForHidUsage(0x000700e4) == 0xe01d &&
                      ScanCodeForHidUsage(0x000700e6) == 0xe038,
                  "Distinguishes left and right modifiers");
  passed &= Check(!ScanCodeForHidUsage(0x000700ff) &&
                      !ScanCodeForHidUsage(0x000c0004) &&
                      !ScanCodeForHidUsage(0x100070004),
                  "Ignores unknown keys and usage pages");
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
