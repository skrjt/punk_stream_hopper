#ifndef PUNK_WINDOWS_NATIVE_HEVC_DECODER_H_
#define PUNK_WINDOWS_NATIVE_HEVC_DECODER_H_

#include <flutter_texture_registrar.h>

#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

struct IDXGIAdapter;

namespace punk_windows {

class NativeHevcDecoder {
 public:
  enum class Status { kReady, kBuffered, kBusy, kNeedKeyFrame, kFailed, kClosed };
  using Reply = std::function<void(Status, const std::string&)>;
  static constexpr std::size_t kMaxAccessUnitBytes = 8 * 1024 * 1024;

  static std::unique_ptr<NativeHevcDecoder> Create(
      IDXGIAdapter* adapter, std::uint32_t width, std::uint32_t height,
      std::uint32_t fps, std::string& error);
  ~NativeHevcDecoder();

  void SetFrameAvailable(std::function<void()> callback);
  void Push(const std::vector<std::uint8_t>& access_unit,
            std::int64_t timestamp_us, bool key_frame, Reply reply,
            std::int64_t trace_sequence = 0);
  std::vector<std::int64_t> TakeTrace();
  const FlutterDesktopGpuSurfaceDescriptor* ReadTexture();
  void Close();

 private:
  class State;
  explicit NativeHevcDecoder(std::unique_ptr<State> state);
  std::unique_ptr<State> state_;
};

}  // namespace punk_windows

#endif  // PUNK_WINDOWS_NATIVE_HEVC_DECODER_H_
