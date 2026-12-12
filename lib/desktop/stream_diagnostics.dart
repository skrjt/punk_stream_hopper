/// Последние измерения входящего видео и соединения WebRTC.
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
  double? roundTripMs,
  String? candidateProtocol,
  bool stalled,
  HostStreamDiagnostics? host,
});

/// Измерения захвата, кодирования и доступной полосы со стороны хоста.
typedef HostStreamDiagnostics = ({
  double? captureFps,
  double? encodedFps,
  double? averageEncodeMs,
  double? availableOutgoingMbps,
  String? qualityLimitationReason,
  String? encoderImplementation,
  bool? powerEfficientEncoder,
});

/// Частота в режиме «Авто» с разными порогами снижения и восстановления.
final class AutomaticStreamFrameRate {
  static const _limitedSamples = 2;
  static const _recoverySamples = 5;

  int _samples = 0;
  int? _limit;

  int? get limit => _limit;

  bool observe(StreamDiagnostics sample) {
    final host = sample.host;
    final available = host?.availableOutgoingMbps;
    final captureFps = host?.captureFps ?? host?.encodedFps ?? 0;
    final moving = captureFps >= 24;
    final limited =
        moving &&
        available != null &&
        available < 4.5 &&
        (host?.qualityLimitationReason == 'bandwidth' ||
            (sample.roundTripMs ?? 0) >= 100);
    final headroom =
        available != null && available >= 7.5 && (sample.roundTripMs ?? 0) < 70;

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

  void reset([int? appliedLimit]) {
    _samples = 0;
    _limit = appliedLimit;
  }
}
