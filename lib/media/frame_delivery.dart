/// Estimates capture-to-arrival delay for complete native video frames.
final class FrameDelivery {
  FrameDelivery(this._nowUs);

  /// Do not reuse a clock estimate after several missing reports.
  static const _expiryUs = 6000000;

  /// Avoid calibration exchanges with more than 10 ms of one-way uncertainty.
  static const _maxTransitUs = 20000;

  /// Local monotonic clock in microseconds.
  final int Function() _nowUs;

  /// Viewer timestamp of the most precise recent exchange.
  int? _calibratedUs;

  /// Time outside host statistics collection for the selected exchange.
  int _transitUs = 0;

  /// Difference between the host and viewer monotonic clocks in microseconds.
  int _offsetUs = 0;

  /// Sum of valid delivery times in the current reporting interval.
  int _sumUs = 0;

  /// Number of frames contributing to the current interval.
  int _frames = 0;

  /// Aligns the clocks using the midpoint of the statistics round trip,
  /// excluding the host's measured processing time.
  void synchronize({required int hostUs, required int processingUs, required int elapsedUs}) {
    if (hostUs <= 0 || processingUs < 0 || processingUs > elapsedUs) return;
    final transit = elapsedUs - processingUs;
    if (transit > _maxTransitUs) return;
    final now = _nowUs();
    final previous = _calibratedUs;
    if (previous != null && now - previous < _expiryUs && transit > _transitUs) return;
    _calibratedUs = now;
    _transitUs = transit;
    _offsetUs = hostUs - now + transit ~/ 2;
  }

  /// Accounts for a complete frame before decoder queuing.
  void receive(int presentationUs) {
    final calibrated = _calibratedUs;
    if (calibrated == null) return;
    final now = _nowUs();
    if (now - calibrated >= _expiryUs) return;
    final delay = now + _offsetUs - presentationUs;
    if (delay < 0 || delay > _expiryUs) return;
    _sumUs += delay;
    _frames++;
  }

  /// Returns mean delivery time in milliseconds and starts a new interval.
  double? takeMeanMs() {
    final result = _frames > 0 ? _sumUs / _frames / 1000 : null;
    _sumUs = 0;
    _frames = 0;
    return result;
  }
}
