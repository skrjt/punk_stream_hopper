#include "desktop_input.h"

#include <algorithm>

#include "input_mapping.h"

namespace punk_windows {
namespace {

struct ButtonFlags {
  DWORD down;
  DWORD up;
  DWORD mouse_data;
};

constexpr std::array<ButtonFlags, 5> kButtonFlags = {{
    {MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP, 0},
    {MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP, 0},
    {MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP, 0},
    {MOUSEEVENTF_XDOWN, MOUSEEVENTF_XUP, XBUTTON1},
    {MOUSEEVENTF_XDOWN, MOUSEEVENTF_XUP, XBUTTON2},
}};

INPUT MouseInput(DWORD flags, DWORD data) {
  INPUT input{};
  input.type = INPUT_MOUSE;
  input.mi.dwFlags = flags;
  input.mi.mouseData = data;
  return input;
}

INPUT KeyboardInput(std::uint32_t scan_code, bool pressed) {
  INPUT input{};
  input.type = INPUT_KEYBOARD;
  input.ki.dwFlags = pressed ? 0 : KEYEVENTF_KEYUP;
  if (scan_code == kPauseScanCode) {
    // SendInput поддерживает префикс E0, для Pause с E1 нужен виртуальный код.
    input.ki.wVk = VK_PAUSE;
    return input;
  }
  input.ki.wScan = static_cast<WORD>(scan_code & 0xff);
  input.ki.dwFlags |= KEYEVENTF_SCANCODE;
  if ((scan_code >> 8) == 0xe0) {
    input.ki.dwFlags |= KEYEVENTF_EXTENDEDKEY;
  }
  return input;
}

}  // namespace

DesktopInput::DesktopInput(SendInputFunction send_input)
    : send_input_(send_input) {
  held_keys_.reserve(120);
}

DesktopInput::~DesktopInput() { ReleaseAll(); }

bool DisplayIdentity::operator==(const DisplayIdentity& other) const {
  return device_name == other.device_name && source_index == other.source_index &&
         width == other.width && height == other.height;
}

bool DesktopInput::SetButton(std::size_t index, bool pressed) {
  if (index >= kButtonFlags.size()) {
    return false;
  }
  if (held_buttons_[index] == pressed) {
    return true;
  }
  const auto& flags = kButtonFlags[index];
  INPUT input = MouseInput(pressed ? flags.down : flags.up, flags.mouse_data);
  if (send_input_(1, &input, sizeof(input)) != 1) {
    return false;
  }
  held_buttons_[index] = pressed;
  return true;
}

bool DesktopInput::Scroll(int dx, int dy) {
  std::array<INPUT, 2> inputs{};
  UINT count = 0;
  if (dx != 0) {
    inputs[count++] = MouseInput(MOUSEEVENTF_HWHEEL, static_cast<DWORD>(dx));
  }
  if (dy != 0) {
    inputs[count++] = MouseInput(MOUSEEVENTF_WHEEL, static_cast<DWORD>(-dy));
  }
  return count == 0 || send_input_(count, inputs.data(), sizeof(INPUT)) == count;
}

bool DesktopInput::SetKey(std::uint32_t scan_code, bool pressed) {
  if (scan_code == 0) {
    return true;
  }
  const auto key = std::find(held_keys_.begin(), held_keys_.end(), scan_code);
  if (!pressed && key == held_keys_.end()) {
    return true;
  }
  INPUT input = KeyboardInput(scan_code, pressed);
  if (send_input_(1, &input, sizeof(input)) != 1) {
    return false;
  }
  if (!pressed) {
    held_keys_.erase(key);
  } else if (key == held_keys_.end()) {
    held_keys_.push_back(scan_code);
  }
  return true;
}

bool DesktopInput::ReleaseAll() {
  bool released = true;
  for (std::size_t index = 0; index < held_buttons_.size(); ++index) {
    released &= SetButton(index, false);
  }
  for (std::size_t index = held_keys_.size(); index > 0; --index) {
    released &= SetKey(held_keys_[index - 1], false);
  }
  return released;
}

bool DesktopInput::HasInputTarget() const { return target_.has_value(); }

bool DesktopInput::PinInputTarget(const DisplayIdentity& identity,
                                  const DisplayGeometry& current) {
  if (!(identity == current.identity) || !ReleaseAll()) {
    return false;
  }
  target_ = current;
  target_invalidated_ = false;
  return true;
}

bool DesktopInput::CheckInputTarget(const std::optional<DisplayGeometry>& current) {
  if (!target_) {
    return true;
  }
  if (!target_invalidated_ && current && current->identity == target_->identity &&
      current->left == target_->left && current->top == target_->top) {
    return true;
  }
  target_invalidated_ = true;
  ReleaseAll();
  return false;
}

bool DesktopInput::ClearInputTarget() {
  target_.reset();
  target_invalidated_ = false;
  return ReleaseAll();
}

}  // namespace punk_windows
