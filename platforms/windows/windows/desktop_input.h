#ifndef PUNK_WINDOWS_DESKTOP_INPUT_H_
#define PUNK_WINDOWS_DESKTOP_INPUT_H_

#include <windows.h>

#include <array>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace punk_windows {

struct DisplayIdentity {
  std::string device_name;
  std::int32_t source_index;
  std::int32_t width;
  std::int32_t height;

  bool operator==(const DisplayIdentity& other) const;
};

struct DisplayGeometry {
  DisplayIdentity identity;
  int left;
  int top;
};

class DesktopInput {
 public:
  using SendInputFunction = decltype(&::SendInput);

  explicit DesktopInput(SendInputFunction send_input = ::SendInput);
  ~DesktopInput();

  DesktopInput(const DesktopInput&) = delete;
  DesktopInput& operator=(const DesktopInput&) = delete;

  bool SetButton(std::size_t index, bool pressed);
  bool Scroll(int dx, int dy);
  bool SetKey(std::uint32_t scan_code, bool pressed);
  bool ReleaseAll();
  bool HasInputTarget() const;
  bool PinInputTarget(const DisplayIdentity& identity,
                      const DisplayGeometry& current);
  bool CheckInputTarget(const std::optional<DisplayGeometry>& current);
  bool ClearInputTarget();

 private:
  SendInputFunction send_input_;
  std::array<bool, 5> held_buttons_{};
  std::vector<std::uint32_t> held_keys_;
  std::optional<DisplayGeometry> target_;
  bool target_invalidated_ = false;
};

}  // namespace punk_windows

#endif
