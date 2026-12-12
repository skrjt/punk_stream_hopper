part of 'desktop_media.dart';

final class _MediaDiagnostics {
  StatsReport? _previous;
  int _stalledSamples = 0;

  StreamDiagnostics? read(
    List<StatsReport> reports,
    RTCVideoValue frame,
    HostStreamDiagnostics? host,
  ) {
    final inbound = reports
        .where(
          (report) =>
              report.type == 'inbound-rtp' &&
              (report.values['kind'] ?? report.values['mediaType']) == 'video',
        )
        .firstOrNull;
    final previous = _previous;
    _previous = inbound;
    final candidate = _selectedCandidatePair(
      reports,
      inbound?.values['transportId'],
    );
    final candidateProtocol = _candidateProtocol(reports, candidate);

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
        averageDecodeMs: null,
        decoderImplementation: null,
        droppedFrames: null,
        keyFramesDecoded: null,
        freezeCount: null,
        codec: null,
        packetLossPercent: null,
        roundTripMs: null,
        candidateProtocol: candidateProtocol,
        stalled: false,
        host: host,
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
    final decodeTime = delta('totalDecodeTime');
    final bufferDelay = delta('jitterBufferDelay');
    final emitted = delta('jitterBufferEmittedCount');
    if (frames == 0 && received != null && received > 0) {
      _stalledSamples++;
    } else {
      _stalledSamples = 0;
    }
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
      averageDecodeMs: decodeTime != null && frames != null && frames > 0
          ? decodeTime * 1000 / frames
          : null,
      decoderImplementation: _codecImplementation(
        values['decoderImplementation'],
      ),
      droppedFrames: dropped?.round(),
      keyFramesDecoded: delta('keyFramesDecoded')?.round(),
      freezeCount: delta('freezeCount')?.round(),
      codec: switch (mimeType) {
        'video/H264' => 'H.264',
        'video/H265' => 'HEVC',
        final String name when name.startsWith('video/') => name.substring(6),
        _ => null,
      },
      packetLossPercent: packets > 0 ? lost! * 100 / packets : null,
      roundTripMs: roundTrip == null ? null : roundTrip * 1000,
      candidateProtocol: candidateProtocol,
      stalled: _stalledSamples >= 2,
      host: host,
    );
  }
}

final class _HostMediaDiagnostics {
  StatsReport? _previousOutbound;

  HostStreamDiagnostics read(List<StatsReport> reports) {
    final outbound = reports
        .where(
          (report) =>
              report.type == 'outbound-rtp' &&
              _isVideo(report) &&
              report.values['active'] != false,
        )
        .firstOrNull;
    final previous = _previousOutbound;
    _previousOutbound = outbound;
    final sourceId = outbound?.values['mediaSourceId'];
    final source = reports
        .where(
          (report) =>
              report.type == 'media-source' &&
              (sourceId == null ? _isVideo(report) : report.id == sourceId),
        )
        .firstOrNull;
    final candidate = _selectedCandidatePair(
      reports,
      outbound?.values['transportId'],
    );
    final elapsed = outbound != null && previous?.id == outbound.id
        ? (outbound.timestamp - previous!.timestamp) / 1000000
        : 0.0;
    double? delta(String field) {
      if (elapsed <= 0) return null;
      final currentValue = _stat(outbound?.values[field]);
      final previousValue = _stat(previous?.values[field]);
      if (currentValue == null ||
          previousValue == null ||
          currentValue < previousValue) {
        return null;
      }
      return currentValue - previousValue;
    }

    final frames = delta('framesEncoded');
    final encodeTime = delta('totalEncodeTime');
    final availableBps = _stat(candidate?.values['availableOutgoingBitrate']);
    return (
      captureFps: _stat(source?.values['framesPerSecond']),
      encodedFps:
          _stat(outbound?.values['framesPerSecond']) ??
          (frames == null ? null : frames / elapsed),
      averageEncodeMs: frames != null && frames > 0 && encodeTime != null
          ? _stat(encodeTime / frames * 1000)
          : null,
      availableOutgoingMbps: availableBps == null
          ? null
          : availableBps / 1000000,
      qualityLimitationReason: _qualityLimitation(
        outbound?.values['qualityLimitationReason'],
      ),
      encoderImplementation: _codecImplementation(
        outbound?.values['encoderImplementation'],
      ),
      powerEfficientEncoder: _statsBool(
        outbound?.values['powerEfficientEncoder'],
      ),
    );
  }
}

bool _isVideo(StatsReport report) =>
    (report.values['kind'] ?? report.values['mediaType']) == 'video';

StatsReport? _selectedCandidatePair(
  List<StatsReport> reports,
  Object? transportId,
) {
  final pairId = reports
      .where(
        (report) =>
            report.type == 'transport' &&
            (transportId == null || report.id == transportId),
      )
      .map((report) => report.values['selectedCandidatePairId'])
      .whereType<String>()
      .firstOrNull;
  return reports
      .where(
        (report) =>
            report.type == 'candidate-pair' &&
            (pairId != null
                ? report.id == pairId
                : (transportId == null ||
                          report.values['transportId'] == transportId) &&
                      report.values['nominated'] == true &&
                      report.values['state'] == 'succeeded'),
      )
      .firstOrNull;
}

String? _candidateProtocol(List<StatsReport> reports, StatsReport? pair) {
  String? findProtocol({required bool local}) {
    final protocol = _pairCandidate(
      reports,
      pair,
      local: local,
    )?.values['protocol'];
    return switch (protocol) {
      String() when protocol.toLowerCase() == 'udp' => 'UDP',
      String() when protocol.toLowerCase() == 'tcp' => 'TCP',
      _ => null,
    };
  }

  final local = findProtocol(local: true);
  final remote = findProtocol(local: false);
  if (local != null && remote != null && local != remote) return null;
  return local ?? remote;
}

StatsReport? _pairCandidate(
  List<StatsReport> reports,
  StatsReport? pair, {
  required bool local,
}) {
  final id = pair?.values[local ? 'localCandidateId' : 'remoteCandidateId'];
  if (id == null) return null;
  final type = local ? 'local-candidate' : 'remote-candidate';
  return reports
      .where((report) => report.type == type && report.id == id)
      .firstOrNull;
}

String? _qualityLimitation(Object? value) => switch (value) {
  'none' || 'cpu' || 'bandwidth' || 'other' => value as String,
  _ => null,
};

String? _codecImplementation(Object? value) {
  if (value is! String) return null;
  final printable = value.replaceAll(RegExp(r'[^ -~]'), '').trim();
  if (printable.isEmpty) return null;
  return printable.substring(0, math.min(printable.length, 48));
}

bool? _statsBool(Object? value) => switch (value) {
  true || 'true' => true,
  false || 'false' => false,
  _ => null,
};

double? _stat(Object? value) {
  final number = switch (value) {
    num() => value.toDouble(),
    String() => double.tryParse(value),
    _ => null,
  };
  return number != null && number.isFinite && number >= 0 ? number : null;
}
