#include "system_keys.h"

#include <flutter/event_stream_handler_functions.h>
#include <flutter/standard_method_codec.h>

namespace psh {
namespace {

constexpr UINT kSystemKey = WM_APP + 0x411;
constexpr LPARAM kRight = 1;
constexpr LPARAM kPressed = 2;

}  // namespace

thread_local SystemKeys* SystemKeys::active_ = nullptr;

SystemKeys::SystemKeys(flutter::PluginRegistrarWindows* registrar)
    : registrar_(registrar),
      channel_(registrar->messenger(), "punk_stream_hopper/windows/system_keys",
               &flutter::StandardMethodCodec::GetInstance()) {
  delegate_ = registrar->RegisterTopLevelWindowProcDelegate(
      [this](HWND window, UINT message, WPARAM generation,
             LPARAM flags) -> std::optional<LRESULT> {
        if (message != kSystemKey) return std::nullopt;
        if (sink_ && window == root_ && generation == generation_) {
          sink_->Success(Value(flutter::EncodableList{
              Value((flags & kRight) != 0), Value((flags & kPressed) != 0)}));
        }
        return 0;
      });
  channel_.SetStreamHandler(
      std::make_unique<flutter::StreamHandlerFunctions<Value>>(
          [this](const Value*, std::unique_ptr<Sink>&& sink) {
            Start(std::move(sink));
            return nullptr;
          },
          [this](const Value*) {
            Stop();
            return nullptr;
          }));
}

SystemKeys::~SystemKeys() {
  Stop();
  channel_.SetStreamHandler(nullptr);
  registrar_->UnregisterTopLevelWindowProcDelegate(delegate_);
}

void SystemKeys::Start(std::unique_ptr<Sink> sink) {
  Stop();
  auto* view = registrar_->GetView();
  view_ = view ? view->GetNativeWindow() : nullptr;
  root_ = view_ ? GetAncestor(view_, GA_ROOT) : nullptr;
  if (!root_ || active_) return;
  // A press that began outside the image must also end locally.
  local_keys_ = {GetAsyncKeyState(VK_LWIN) < 0, GetAsyncKeyState(VK_RWIN) < 0};
  hook_ = SetWindowsHookExW(WH_KEYBOARD_LL, Filter, GetModuleHandleW(nullptr), 0);
  if (!hook_) return;  // Ordinary Flutter key events remain available.
  ++generation_;
  sink_ = std::move(sink);
  active_ = this;
}

void SystemKeys::Stop() {
  if (active_ == this) active_ = nullptr;
  if (hook_) UnhookWindowsHookEx(hook_);
  hook_ = nullptr;
  sink_.reset();
}

LRESULT CALLBACK SystemKeys::Filter(int action, WPARAM message, LPARAM data) {
  auto* self = active_;
  if (action == HC_ACTION && self && GetForegroundWindow() == self->root_ &&
      GetFocus() == self->view_) {
    const auto& key = *reinterpret_cast<const KBDLLHOOKSTRUCT*>(data);
    if ((key.vkCode == VK_LWIN || key.vkCode == VK_RWIN) &&
        !(key.flags & LLKHF_INJECTED)) {
      const bool right = key.vkCode == VK_RWIN;
      const bool pressed = !(key.flags & LLKHF_UP);
      if (self->local_keys_[right]) {
        self->local_keys_[right] = pressed;
      } else {
        // Queue only the side and transition. No Flutter calls inside the hook.
        const LPARAM flags = (right ? kRight : 0) | (pressed ? kPressed : 0);
        if (PostMessageW(self->root_, kSystemKey, self->generation_, flags)) {
          return 1;
        }
      }
    }
  }
  return CallNextHookEx(nullptr, action, message, data);
}

}  // namespace psh
