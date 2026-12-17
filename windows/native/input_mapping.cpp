#include "input_mapping.h"

#include <algorithm>
#include <array>
#include <cmath>

namespace psh {
namespace {

constexpr std::array<std::int64_t, 5> kFlutterButtonMasks = {1, 2, 4, 8, 16};

}  // namespace

std::optional<int> PixelCoordinate(double value, int origin, int extent) {
  if (!std::isfinite(value) || extent <= 0) {
    return std::nullopt;
  }
  const double normalized = std::clamp(value, 0.0, 1.0);
  return origin + static_cast<int>(std::lround(normalized * (extent - 1)));
}

bool IsKeyboardScanCode(std::int64_t code) {
  return (code >= 1 && code <= 0x7f) ||
         (code >= 0xe001 && code <= 0xe07f) || code == kPauseScanCode;
}

std::optional<std::size_t> MouseButtonIndex(std::int64_t mask) {
  const auto button = std::find(kFlutterButtonMasks.begin(),
                                kFlutterButtonMasks.end(), mask);
  if (button == kFlutterButtonMasks.end()) {
    return std::nullopt;
  }
  return static_cast<std::size_t>(button - kFlutterButtonMasks.begin());
}

std::optional<int> WheelDelta(double pixels) {
  if (!std::isfinite(pixels)) {
    return std::nullopt;
  }
  constexpr double kMaximumPixels = 1000;
  constexpr int kWheelUnitsPerNotch = 120;
  constexpr double kPixelsPerNotch = 100;
  const double bounded = std::clamp(pixels, -kMaximumPixels, kMaximumPixels);
  return static_cast<int>(std::lround(bounded * kWheelUnitsPerNotch /
                                      kPixelsPerNotch));
}

}  // namespace psh
