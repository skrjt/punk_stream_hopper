#ifndef PSH_WINDOWS_INPUT_MAPPING_H_
#define PSH_WINDOWS_INPUT_MAPPING_H_

#include <cstddef>
#include <cstdint>
#include <optional>

namespace psh {

inline constexpr std::uint32_t kPauseScanCode = 0xe11d45;

std::optional<int> PixelCoordinate(double value, int origin, int extent);
std::uint32_t ScanCodeForHidUsage(std::int64_t usage);
std::optional<std::size_t> MouseButtonIndex(std::int64_t mask);
std::optional<int> WheelDelta(double pixels);

}  // namespace psh

#endif
