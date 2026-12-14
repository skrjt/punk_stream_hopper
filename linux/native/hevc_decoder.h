#ifndef PSH_LINUX_HEVC_DECODER_H_
#define PSH_LINUX_HEVC_DECODER_H_

#include <flutter_linux/flutter_linux.h>

// Registers the HEVC texture channel for one Flutter engine.
void RegisterHevcDecoder(FlBinaryMessenger* messenger,
                         FlTextureRegistrar* registrar);

#endif  // PSH_LINUX_HEVC_DECODER_H_
