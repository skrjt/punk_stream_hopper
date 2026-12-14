#ifndef PSH_WINDOWS_HEVC_CAPTURE_H_
#define PSH_WINDOWS_HEVC_CAPTURE_H_

#include <atomic>
#include <cstdint>
#include <functional>
#include <string>
#include <vector>

namespace psh {

struct CaptureProfile {
  std::string source;
  unsigned width;
  unsigned height;
  unsigned fps;
  unsigned bitrate;
};

struct EncodedFrame {
  std::vector<std::uint8_t> bytes;
  std::int64_t timestamp_us = 0;
  bool key_frame = false;
};

// Monotonic time shared with the host statistics exchange.
std::int64_t CaptureClockUs();

// Runs on one worker thread. A probe submits synthetic frames only.
bool RunHevcCapture(const CaptureProfile& profile, bool probe,
                    const std::atomic<bool>& stop,
                    std::atomic<bool>& key_frame,
                    const std::function<void(EncodedFrame)>& emit);

}  // namespace psh

#endif  // PSH_WINDOWS_HEVC_CAPTURE_H_
