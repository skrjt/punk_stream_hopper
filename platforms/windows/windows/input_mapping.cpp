#include "input_mapping.h"

#include <algorithm>
#include <array>
#include <cmath>

namespace punk_windows {
namespace {

// Коды Scan Set 1 для страницы клавиатуры USB HID начиная с Usage 0x04 (A).
// https://learn.microsoft.com/windows/win32/inputdev/about-keyboard-input#scan-codes
constexpr std::array<std::uint32_t, 0x70> kKeyboardScanCodes = {
    // Буквы A–Z (0x04–0x1d).
    0x1e, 0x30, 0x2e, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25,
    0x26, 0x32, 0x31, 0x18, 0x19, 0x10, 0x13, 0x1f, 0x14, 0x16, 0x2f,
    0x11, 0x2d, 0x15, 0x2c,
    // Цифры, знаки и управляющие клавиши (0x1e–0x39).
    0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x1c,
    0x01, 0x0e, 0x0f, 0x39, 0x0c, 0x0d, 0x1a, 0x1b, 0x2b, 0x2b, 0x27,
    0x28, 0x29, 0x33, 0x34, 0x35, 0x3a,
    // F1–F12 и навигация (0x3a–0x52).
    0x3b, 0x3c, 0x3d, 0x3e, 0x3f, 0x40, 0x41, 0x42, 0x43, 0x44, 0x57,
    0x58, 0xe037, 0x46, kPauseScanCode, 0xe052, 0xe047, 0xe049, 0xe053,
    0xe04f, 0xe051, 0xe04d, 0xe04b, 0xe050, 0xe048,
    // Цифровой блок, клавиша ISO, контекстное меню и F13–F24 (0x53–0x73).
    0x45, 0xe035, 0x37, 0x4a, 0x4e, 0xe01c, 0x4f, 0x50, 0x51, 0x4b, 0x4c,
    0x4d, 0x47, 0x48, 0x49, 0x52, 0x53, 0x56, 0xe05d, 0, 0x59, 0x64,
    0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x6b, 0x6c, 0x6d, 0x6e, 0x76,
};

constexpr std::array<std::uint32_t, 8> kModifierScanCodes = {
    0x1d, 0x2a, 0x38, 0xe05b, 0xe01d, 0x36, 0xe038, 0xe05c,
};

constexpr std::array<std::int64_t, 5> kFlutterButtonMasks = {1, 2, 4, 8, 16};

}  // namespace

std::optional<int> PixelCoordinate(double value, int origin, int extent) {
  if (!std::isfinite(value) || extent <= 0) {
    return std::nullopt;
  }
  const double normalized = std::clamp(value, 0.0, 1.0);
  return origin + static_cast<int>(std::lround(normalized * (extent - 1)));
}

std::uint32_t ScanCodeForHidUsage(std::int64_t usage) {
  constexpr std::int64_t kFirstKey = 0x00070004;
  constexpr std::int64_t kFirstModifier = 0x000700e0;
  if (usage >= kFirstKey && usage <= 0x00070073) {
    return kKeyboardScanCodes[static_cast<std::size_t>(usage - kFirstKey)];
  }
  if (usage >= kFirstModifier && usage <= 0x000700e7) {
    return kModifierScanCodes[static_cast<std::size_t>(usage - kFirstModifier)];
  }
  return 0;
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

}  // namespace punk_windows
