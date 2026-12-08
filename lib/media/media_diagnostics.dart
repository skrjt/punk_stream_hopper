part of 'desktop_media.dart';

final class _MediaDiagnostics {
  StatsReport? _previous;
  int _stalledSamples = 0;

  StreamDiagnostics? read(List<StatsReport> reports, RTCVideoValue frame) {
    final inbound = reports
        .where(
          (report) =>
              report.type == 'inbound-rtp' &&
              (report.values['kind'] ?? report.values['mediaType']) == 'video',
        )
        .firstOrNull;
    final previous = _previous;
    _previous = inbound;

    if (inbound == null) {
      _stalledSamples = 0;
      if (frame.width <= 0 || frame.height <= 0) return null;
      return (
        width: frame.width.round(),
        height: frame.height.round(),
        fps: null,
        bitrateMbps: null,
        jitterMs: null,
        jitterBufferMs: null,
        droppedFrames: null,
        codec: null,
        packetLossPercent: null,
        roundTripMs: null,
        stalled: false,
      );
    }
    final values = inbound.values;
    final duration = previous != null && previous.id == inbound.id
        ? (inbound.timestamp - previous.timestamp) / 1000000
        : 0.0;
    double? delta(String name) {
      if (duration <= 0 || previous == null) return null;
      final now = _stat(values[name]);
      final old = _stat(previous.values[name]);
      if (now == null || old == null || now < old) return null;
      return now - old;
    }

    final frames = delta('framesDecoded');
    final bytes = delta('bytesReceived');
    final received = delta('packetsReceived');
    final lost = delta('packetsLost');
    final dropped = delta('framesDropped');
    final bufferDelay = delta('jitterBufferDelay');
    final emitted = delta('jitterBufferEmittedCount');
    if (frames == 0 && received != null && received > 0) {
      _stalledSamples++;
    } else {
      _stalledSamples = 0;
    }
    final pairId = reports
        .where((report) => report.type == 'transport')
        .map((report) => report.values['selectedCandidatePairId'])
        .whereType<String>()
        .firstOrNull;
    final candidate = reports
        .where(
          (report) =>
              report.type == 'candidate-pair' &&
              (pairId != null
                  ? report.id == pairId
                  : report.values['nominated'] == true &&
                        report.values['state'] == 'succeeded'),
        )
        .firstOrNull;
    final packets = received != null && lost != null ? received + lost : 0.0;
    final jitter = _stat(values['jitter']);
    final roundTrip = _stat(candidate?.values['currentRoundTripTime']);
    final codecId = values['codecId'];
    final mimeType = reports
        .where((report) => report.type == 'codec' && report.id == codecId)
        .firstOrNull
        ?.values['mimeType'];
    return (
      width: frame.width > 0 ? frame.width.round() : null,
      height: frame.height > 0 ? frame.height.round() : null,
      fps:
          _stat(values['framesPerSecond']) ??
          (frames == null ? null : frames / duration),
      bitrateMbps: bytes == null ? null : bytes * 8 / duration / 1000000,
      jitterMs: jitter == null ? null : jitter * 1000,
      jitterBufferMs: bufferDelay != null && emitted != null && emitted > 0
          ? bufferDelay * 1000 / emitted
          : null,
      droppedFrames: dropped?.round(),
      codec: switch (mimeType) {
        'video/H264' => 'H.264',
        final String name when name.startsWith('video/') => name.substring(6),
        _ => null,
      },
      packetLossPercent: packets > 0 ? lost! * 100 / packets : null,
      roundTripMs: roundTrip == null ? null : roundTrip * 1000,
      stalled: _stalledSamples >= 2,
    );
  }
}

double? _stat(Object? value) {
  final number = switch (value) {
    num() => value.toDouble(),
    String() => double.tryParse(value),
    _ => null,
  };
  return number != null && number.isFinite && number >= 0 ? number : null;
}
