/// A requested local route could not be established or verified.
final class MediaRouteException extends FormatException {
  const MediaRouteException(super.message);
}

/// The requested frame rate requires a different video transport.
final class HighFrameRateException extends FormatException {
  const HighFrameRateException() : super('Rates above 60 FPS require native HEVC.');
}

/// Native video resolution is fixed for the duration of a connection.
final class FixedResolutionError extends StateError {
  FixedResolutionError() : super('Native HEVC resolution is set at connection time.');
}
