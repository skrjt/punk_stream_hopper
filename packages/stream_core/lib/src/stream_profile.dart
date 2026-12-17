import 'dart:math' as math;

/// Target video dimensions in pixels and frame rate in frames per second.
typedef StreamProfile = ({int width, int height, int fps});

/// Desktop dimensions in physical pixels, independent of video resolution.
typedef StreamDesktopSize = ({int width, int height});

/// Signed wire values retained for compatibility with earlier viewers.
/// The application always requests virtualPrimary and hosts own their layout.
enum StreamDisplayMode {
  /// Makes the virtual display primary and mirrors it to attached displays.
  primary,

  /// Adds an independent virtual desktop.
  extended,

  /// Shares the current primary display.
  existing,

  /// Makes the virtual display primary without mirroring.
  virtualPrimary,
}

/// Default capture bounds when viewer dimensions are unavailable.
const StreamProfile automaticStreamProfile = (width: 3840, height: 2160, fps: 60);

/// Default video bounds for automatic quality.
const StreamProfile automaticStreamQuality = (width: 2560, height: 1440, fps: 60);

/// Shared upper bound for capture, decoding and the signed stream profile.
const maxStreamFrameRate = 240;

/// Maximum width or height in pixels.
const maxStreamDimension = 7680;

/// Maximum total pixel count of a single frame.
const maxStreamPixels = 3840 * 2160;

/// Resolves desktop and video sizes within the shared pixel budget.
abstract final class StreamGeometry {
  /// Checks desktop readability and frame size limits.
  static bool isValidDesktop(StreamDesktopSize size) => size.width >= 320 && size.height >= 240 && fits(size.width, size.height);

  /// Checks the supported frame rates and image dimensions.
  static bool isValidProfile(StreamProfile profile) =>
      profile.fps >= 1 && profile.fps <= maxStreamFrameRate && fits(profile.width, profile.height);

  /// Checks alignment, per-axis limits and the total pixel budget.
  static bool fits(int width, int height) =>
      width >= 2 &&
      width <= maxStreamDimension &&
      width.isEven &&
      height >= 2 &&
      height <= maxStreamDimension &&
      height.isEven &&
      width * height <= maxStreamPixels;

  /// Fits the viewer display within the 4K pixel budget.
  static StreamProfile viewerProfile({required double width, required double height, int fps = 60}) {
    if (width.isFinite && height.isFinite && width >= 320 && height >= 240) {
      final scale = math.min(
        1.0,
        math.min(math.sqrt(maxStreamPixels / width / height), math.min(maxStreamDimension / width, maxStreamDimension / height)),
      );
      final pixelsWide = (width * scale).floor() & ~1;
      final pixelsHigh = (height * scale).floor() & ~1;
      if (pixelsWide >= 320 && pixelsHigh >= 240) {
        return (width: pixelsWide, height: pixelsHigh, fps: fps);
      }
    }
    return (width: automaticStreamProfile.width, height: automaticStreamProfile.height, fps: fps);
  }

  /// Fits video within the requested bounds while preserving the desktop aspect ratio.
  static StreamProfile forDesktop(StreamProfile quality, StreamDesktopSize desktop) {
    final width = math.min(quality.width, desktop.width);
    final height = math.min(quality.height, desktop.height);
    return (
      width: math.max(2, math.min(width, height * desktop.width ~/ desktop.height) & ~1),
      height: math.max(2, math.min(height, width * desktop.height ~/ desktop.width) & ~1),
      fps: quality.fps,
    );
  }

  /// Uses the viewer desktop as the default video size. Only the host knows
  /// the source aspect ratio needed to fit an explicit video profile.
  static StreamProfile? viewerEncoding(StreamProfile? quality, StreamDesktopSize? desktop) {
    if (quality != null || desktop == null) return quality;
    return (width: desktop.width, height: desktop.height, fps: automaticStreamProfile.fps);
  }

  /// Fits physical viewer dimensions to a supported desktop size.
  static StreamDesktopSize viewerDesktop({required double width, required double height}) {
    final profile = viewerProfile(width: width, height: height);
    return (width: profile.width, height: profile.height);
  }
}
