/// Latest measurements of received video and network conditions.
typedef StreamDiagnostics = ({
  int? width,
  int? height,
  double? fps,
  double? bitrateMbps,
  double? jitterMs,
  double? jitterBufferMs,
  double? averageDecodeMs,
  String? decoderImplementation,
  int? droppedFrames,
  int? keyFramesDecoded,
  int? freezeCount,
  String? codec,
  double? packetLossPercent,
  double? frameDeliveryMs,
  double? receiverProcessingMs,
  double? roundTripMs,
  String? candidateProtocol,
  bool stalled,
  HostStreamDiagnostics? host,
});

/// Host capture, encoding and available bandwidth measurements.
typedef HostStreamDiagnostics = ({
  double? captureFps,
  double? encodedFps,
  double? averageEncodeMs,
  double? availableOutgoingMbps,
  String? qualityLimitationReason,
  String? encoderImplementation,
  bool? powerEfficientEncoder,
});

/// Viewer-facing assessment of the latest playback interval.
enum StreamQuality {
  /// Playback and round-trip measurements show no signs of degradation.
  excellent,

  /// Responsiveness or smoothness may be reduced.
  fair,

  /// A severe delay or interruption affects the session.
  poor,
}

/// Most significant symptom in a single diagnostics sample.
enum StreamHealth {
  /// Either playback or round-trip evidence is missing.
  insufficient(null),

  /// Video is playing with no reported issues.
  healthy(StreamQuality.excellent),

  /// Frames stopped arriving at the decoder output.
  stalled(StreamQuality.poor),

  /// Playback paused during the sample.
  frozen(StreamQuality.poor),

  /// Packet loss can interrupt playback.
  severeLoss(StreamQuality.poor),

  /// The round trip is long enough to disrupt interaction.
  highLatency(StreamQuality.poor),

  /// Irregular packet arrival coincides with dropped frames.
  unstablePlayback(StreamQuality.poor),

  /// Delivery or receiver processing causes severe video delay.
  severeVideoDelay(StreamQuality.poor),

  /// Video takes longer than usual to arrive or decode.
  videoDelay(StreamQuality.fair),

  /// Frames spend too long in the playback buffer.
  excessiveBuffering(StreamQuality.poor),

  /// The round trip can slow down interaction.
  elevatedLatency(StreamQuality.fair),

  /// Some video packets were lost.
  packetLoss(StreamQuality.fair),

  /// Playback buffering adds noticeable delay.
  buffering(StreamQuality.fair),

  /// Incoming packets arrive at irregular intervals.
  jitter(StreamQuality.fair),

  /// The receiver skipped frames during playback.
  droppedFrames(StreamQuality.fair),

  /// The host reduced quality to fit the available bandwidth.
  bandwidthLimited(StreamQuality.fair),

  /// The host reduced quality due to processor load.
  cpuLimited(StreamQuality.fair);

  const StreamHealth(this.quality);

  /// Overall rating, or null when the sample is inconclusive.
  final StreamQuality? quality;

  /// Prioritizes interruptions and severe delays over milder symptoms.
  static StreamHealth assess(StreamDiagnostics sample) {
    if (sample.stalled) return stalled;
    if ((sample.freezeCount ?? 0) > 0) return frozen;
    if ((sample.packetLossPercent ?? 0) >= 2) return severeLoss;
    if ((sample.roundTripMs ?? 0) >= 150) return highLatency;
    final dropped = (sample.droppedFrames ?? 0) > 0;
    if (dropped && (sample.jitterMs ?? 0) >= 30) return unstablePlayback;
    if ((sample.jitterBufferMs ?? 0) >= 100) return excessiveBuffering;
    final videoDelayMs = sample.frameDeliveryMs ?? sample.receiverProcessingMs ?? 0;
    if (videoDelayMs >= 100) return severeVideoDelay;

    if ((sample.roundTripMs ?? 0) >= 70) return elevatedLatency;
    if ((sample.packetLossPercent ?? 0) >= 1) return packetLoss;
    if ((sample.jitterBufferMs ?? 0) >= 50) return buffering;
    if (videoDelayMs >= 50) return videoDelay;
    if (dropped) return droppedFrames;
    if ((sample.jitterMs ?? 0) >= 15) return jitter;
    if (sample.host?.qualityLimitationReason == 'bandwidth') return bandwidthLimited;
    if (sample.host?.qualityLimitationReason == 'cpu') return cpuLimited;

    final playing = (sample.fps ?? 0) > 0 || sample.averageDecodeMs != null;
    return playing && sample.roundTripMs != null ? healthy : insufficient;
  }
}

/// Adaptive frame rate with separate congestion and recovery thresholds.
final class AutomaticStreamFrameRate {
  /// Evidence needed before reducing the frame rate.
  static const _limitedSamples = 2;

  /// Sustained headroom needed before restoring full quality.
  static const _recoverySamples = 5;

  /// Consecutive samples supporting the next transition.
  int _samples = 0;

  /// Proposed cap in frames per second.
  int? _limit;

  /// Current cap or null at unrestricted quality.
  int? get limit => _limit;

  /// Consumes one measurement and reports a change of target.
  bool observe(StreamDiagnostics sample) {
    final host = sample.host;
    final available = host?.availableOutgoingMbps;
    final captureFps = host?.captureFps ?? host?.encodedFps ?? 0;
    final moving = captureFps >= 24;
    final limited =
        moving &&
        available != null &&
        available < 4.5 &&
        (host?.qualityLimitationReason == 'bandwidth' || (sample.roundTripMs ?? 0) >= 100);
    final headroom = available != null && available >= 7.5 && (sample.roundTripMs ?? 0) < 70;

    if (_limit == null) {
      _samples = limited ? _samples + 1 : 0;
      if (_samples < _limitedSamples) return false;
      _limit = 30;
    } else {
      _samples = headroom ? _samples + 1 : 0;
      if (_samples < _recoverySamples) return false;
      _limit = null;
    }
    _samples = 0;
    return true;
  }

  /// Clears accumulated evidence and adopts the last applied limit.
  void reset([int? appliedLimit]) {
    _samples = 0;
    _limit = appliedLimit;
  }
}
