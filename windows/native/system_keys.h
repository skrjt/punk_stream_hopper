#ifndef PSH_WINDOWS_SYSTEM_KEYS_H_
#define PSH_WINDOWS_SYSTEM_KEYS_H_

#include <flutter/event_channel.h>
#include <flutter/plugin_registrar_windows.h>

#include <array>

namespace psh {

// Routes the logo keys to the focused remote view before Explorer handles them.
class SystemKeys final : public flutter::Plugin {
 public:
  explicit SystemKeys(flutter::PluginRegistrarWindows* registrar);
  ~SystemKeys() override;

 private:
  using Value = flutter::EncodableValue;
  using Sink = flutter::EventSink<Value>;

  static LRESULT CALLBACK Filter(int action, WPARAM message, LPARAM data);
  void Start(std::unique_ptr<Sink> sink);
  void Stop();

  // The hook runs on the installing Flutter platform thread.
  static thread_local SystemKeys* active_;
  flutter::PluginRegistrarWindows* registrar_;
  flutter::EventChannel<Value> channel_;
  std::unique_ptr<Sink> sink_;
  int delegate_;
  HWND view_ = nullptr;
  HWND root_ = nullptr;
  HHOOK hook_ = nullptr;
  WPARAM generation_ = 0;
  std::array<bool, 2> local_keys_{};
};

}  // namespace psh

#endif
