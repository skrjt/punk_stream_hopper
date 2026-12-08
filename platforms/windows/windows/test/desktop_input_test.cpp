#include "desktop_input.h"

#include <iostream>
#include <vector>

namespace {

std::vector<INPUT> events;
bool fail_next_send = false;

UINT WINAPI RecordInput(UINT count, LPINPUT inputs, int) {
  if (fail_next_send) {
    fail_next_send = false;
    return 0;
  }
  events.insert(events.end(), inputs, inputs + count);
  return count;
}

bool Check(bool condition, const char* message) {
  if (!condition) {
    std::cerr << message << '\n';
  }
  return condition;
}

bool ReleasesOnlyHeldInput() {
  events.clear();
  punk_windows::DesktopInput input(RecordInput);
  input.SetKey(0xe01d, false);
  input.SetKey(0xe01d, true);
  input.SetButton(0, true);
  input.SetKey(0x1e, true);
  input.SetKey(0x1e, false);
  const bool released = input.ReleaseAll();
  const bool released_again = input.ReleaseAll();
  return Check(released && released_again && events.size() == 6 &&
                   events[0].ki.dwFlags ==
                       (KEYEVENTF_SCANCODE | KEYEVENTF_EXTENDEDKEY) &&
                   events[4].type == INPUT_MOUSE &&
                   events[4].mi.dwFlags == MOUSEEVENTF_LEFTUP &&
                   events[5].type == INPUT_KEYBOARD &&
                   events[5].ki.wScan == 0x1d &&
                   events[5].ki.dwFlags ==
                       (KEYEVENTF_SCANCODE | KEYEVENTF_EXTENDEDKEY | KEYEVENTF_KEYUP),
               "Отпускает только удерживаемые клавиши и кнопки");
}

bool RetriesFailedRelease() {
  events.clear();
  punk_windows::DesktopInput input(RecordInput);
  input.SetButton(2, true);
  input.SetKey(0x1e, true);
  fail_next_send = true;
  const bool released = input.ReleaseAll();
  const bool retried = input.ReleaseAll();
  return Check(!released && retried && events.size() == 4 &&
                   events[2].ki.dwFlags == (KEYEVENTF_SCANCODE | KEYEVENTF_KEYUP) &&
                   events[3].mi.dwFlags == MOUSEEVENTF_MIDDLEUP,
               "Повторяет только неудачное отпускание после ошибки Windows");
}

bool IgnoresFailedPress() {
  events.clear();
  punk_windows::DesktopInput input(RecordInput);
  fail_next_send = true;
  const bool pressed = input.SetKey(0x1e, true);
  const bool released = input.ReleaseAll();
  return Check(!pressed && released && events.empty(),
               "Пропускает отпускание после неудачного нажатия");
}

bool ScrollsDownAndRight() {
  events.clear();
  punk_windows::DesktopInput input(RecordInput);
  const bool scrolled = input.Scroll(120, 120);
  return Check(scrolled && events.size() == 2 &&
                   events[0].mi.dwFlags == MOUSEEVENTF_HWHEEL &&
                   static_cast<LONG>(events[0].mi.mouseData) == 120 &&
                   events[1].mi.dwFlags == MOUSEEVENTF_WHEEL &&
                   static_cast<LONG>(events[1].mi.mouseData) == -120,
               "Переводит прокрутку вниз и вправо в направления Windows");
}

const punk_windows::DisplayGeometry primary{
    {R"(\\.\DISPLAY2)", 1, 2560, 1440}, 0, 0,
};

bool RejectsOutdatedPin() {
  events.clear();
  punk_windows::DesktopInput input(RecordInput);
  auto selected = primary.identity;
  selected.source_index = 0;
  const bool pinned = input.PinInputTarget(selected, primary);
  return Check(!pinned && !input.HasInputTarget(),
               "Отказывает в привязке со старым индексом источника");
}

bool DetectsChangedDisplay() {
  events.clear();
  punk_windows::DesktopInput input(RecordInput);
  auto replacement = primary;
  replacement.identity.device_name = R"(\\.\DISPLAY1)";
  const bool pinned = input.PinInputTarget(primary.identity, primary);
  const bool original_allowed = input.CheckInputTarget(primary);
  const bool replacement_allowed = input.CheckInputTarget(replacement);
  const bool restored_allowed = input.CheckInputTarget(primary);
  return Check(pinned && original_allowed && !replacement_allowed &&
                   !restored_allowed,
               "Смена основного дисплея блокирует ввод до новой привязки");
}

bool DetectsChangedDisplayGeometry() {
  events.clear();
  punk_windows::DesktopInput input(RecordInput);
  auto moved = primary;
  moved.left = -1920;
  auto resized = primary;
  resized.identity.height = 1080;
  bool passed = true;
  for (const auto& geometry : {moved, resized}) {
    passed &= input.PinInputTarget(primary.identity, primary);
    passed &= !input.CheckInputTarget(geometry);
  }
  return Check(passed, "Смена позиции или размеров дисплея блокирует ввод");
}

bool ReleasesInputWhenDisplayDisappears() {
  events.clear();
  punk_windows::DesktopInput input(RecordInput);
  input.PinInputTarget(primary.identity, primary);
  input.SetButton(0, true);
  input.SetKey(0x1e, true);
  fail_next_send = true;

  const bool missing_allowed = input.CheckInputTarget(std::nullopt);
  const bool cleared = input.ClearInputTarget();
  const bool after_clear_allowed = input.CheckInputTarget(std::nullopt);
  return Check(!missing_allowed && cleared && after_clear_allowed &&
                   !input.HasInputTarget() && events.size() == 4 &&
                   events[2].ki.dwFlags == (KEYEVENTF_SCANCODE | KEYEVENTF_KEYUP) &&
                   events[3].mi.dwFlags == MOUSEEVENTF_LEFTUP,
               "Отпускает ввод при потере дисплея и повторяет отпускание при сбросе");
}

}  // namespace

int main() {
  bool passed = ReleasesOnlyHeldInput();
  passed &= RetriesFailedRelease();
  passed &= IgnoresFailedPress();
  passed &= ScrollsDownAndRight();
  passed &= RejectsOutdatedPin();
  passed &= DetectsChangedDisplay();
  passed &= DetectsChangedDisplayGeometry();
  passed &= ReleasesInputWhenDisplayDisappears();
  return passed ? 0 : 1;
}
