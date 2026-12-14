#ifndef PSH_LINUX_HEVC_CAPTURE_H_
#define PSH_LINUX_HEVC_CAPTURE_H_

#include <flutter_linux/flutter_linux.h>

// Registers the HEVC sender and its encoded frame stream.
void RegisterHevcCapture(FlBinaryMessenger* messenger);

#endif  // PSH_LINUX_HEVC_CAPTURE_H_
