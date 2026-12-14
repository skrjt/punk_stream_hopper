#include "hevc_capture.h"

#include <cstdio>

int main(int argc, char** argv) {
  std::atomic<bool> stopped{false};
  std::atomic<bool> force_key_frame{false};
  const auto probe = [&](unsigned width, unsigned height, unsigned fps) {
    return psh::RunHevcCapture({"", width, height, fps, 40000000}, true,
                               stopped, force_key_frame, {});
  };
  if (probe(1921, 1080, 120) || probe(1920, 1080, 0) ||
      probe(1920, 1080, 121) || probe(7680, 4320, 120)) {
    std::fprintf(stderr, "Accepted an invalid capture profile\n");
    return 1;
  }
  // Only synthetic GPU textures enter this test. No output is duplicated.
  if (argc == 2 && std::string(argv[1]) == "--hardware" &&
      !probe(1920, 1080, 120)) {
    std::fprintf(stderr, "No usable 1080p120 hardware HEVC encoder\n");
    return 1;
  }
  return 0;
}
