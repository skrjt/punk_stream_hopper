part of 'desktop_media.dart';

/// Computes viewer rates from successive inbound reports.
final class _MediaDiagnostics {
  /// Previous inbound sample for counter differences.
  StatsReport? _previous;

  /// Consecutive intervals without video progress.
  int _stalledSamples = 0;

  /// Computes video and route metrics and advances the sampling baseline.
  StreamDiagnostics? read(List<StatsReport> reports, RTCVideoValue frame, HostStreamDiagnostics? host) {
    final inbound = reports
        .where((report) => report.type == 'inbound-rtp' && (report.values['kind'] ?? report.values['mediaType']) == 'video')
        .firstOrNull;
    final previous = _previous;
    _previous = inbound;
    final candidate = _MediaStats.selectedCandidatePair(reports, inbound?.values['transportId']);
    final candidateProtocol = _MediaStats.candidateProtocol(reports, candidate);
    final roundTripMs = _MediaStats.roundTripMs(candidate);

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
        frameDeliveryMs: null,
        receiverProcessingMs: null,
        roundTripMs: roundTripMs,
        candidateProtocol: candidateProtocol,
        stalled: false,
        host: host,
      );
    }
    final values = inbound.values;
    final duration = previous != null && previous.id == inbound.id ? (inbound.timestamp - previous.timestamp) / 1000000 : 0.0;
    double? delta(String name) {
      if (duration <= 0 || previous == null) return null;
      final now = _MediaStats.number(values[name]);
      final old = _MediaStats.number(previous.values[name]);
      if (now == null || old == null || now < old) return null;
      return now - old;
    }

    final frames = delta('framesDecoded');
    final bytes = delta('bytesReceived');
    final received = delta('packetsReceived');
    final lost = delta('packetsLost');
    final dropped = delta('framesDropped');
    final decodeTime = delta('totalDecodeTime');
    final processing = delta('totalProcessingDelay');
    final bufferDelay = delta('jitterBufferDelay');
    final emitted = delta('jitterBufferEmittedCount');
    if (frames == 0 && received != null && received > 0) {
      _stalledSamples++;
    } else {
      _stalledSamples = 0;
    }
    final packets = received != null && lost != null ? received + lost : 0.0;
    final jitter = _MediaStats.number(values['jitter']);
    final codecId = values['codecId'];
    final mimeType = reports.where((report) => report.type == 'codec' && report.id == codecId).firstOrNull?.values['mimeType'];
    return (
      width: frame.width > 0 ? frame.width.round() : null,
      height: frame.height > 0 ? frame.height.round() : null,
      fps: _MediaStats.number(values['framesPerSecond']) ?? (frames == null ? null : frames / duration),
      bitrateMbps: bytes == null ? null : bytes * 8 / duration / 1000000,
      jitterMs: jitter == null ? null : jitter * 1000,
      jitterBufferMs: bufferDelay != null && emitted != null && emitted > 0 ? bufferDelay * 1000 / emitted : null,
      averageDecodeMs: decodeTime != null && frames != null && frames > 0 ? decodeTime * 1000 / frames : null,
      decoderImplementation: _MediaStats.codecImplementation(values['decoderImplementation']),
      droppedFrames: dropped?.round(),
      keyFramesDecoded: delta('keyFramesDecoded')?.round(),
      freezeCount: delta('freezeCount')?.round(),
      codec: switch (mimeType) {
        'video/H264' => 'H.264',
        'video/H265' => 'HEVC',
        final String name when name.startsWith('video/') => name.substring(6),
        _ => null,
      },
      frameDeliveryMs: null,
      receiverProcessingMs: processing != null && frames != null && frames > 0 ? processing * 1000 / frames : null,
      packetLossPercent: packets > 0 ? lost! * 100 / packets : null,
      roundTripMs: roundTripMs,
      candidateProtocol: candidateProtocol,
      stalled: _stalledSamples >= 2,
      host: host,
    );
  }
}

/// Computes capture and encoding statistics for a host.
final class _HostMediaDiagnostics {
  /// Last outbound counters for the current sender.
  StatsReport? _previousOutbound;

  /// Returns the current host measurements and advances the baseline.
  HostStreamDiagnostics read(List<StatsReport> reports) {
    final outbound = reports
        .where((report) => report.type == 'outbound-rtp' && _MediaStats.isVideo(report) && report.values['active'] != false)
        .firstOrNull;
    final previous = _previousOutbound;
    _previousOutbound = outbound;
    final sourceId = outbound?.values['mediaSourceId'];
    final source = reports
        .where((report) => report.type == 'media-source' && (sourceId == null ? _MediaStats.isVideo(report) : report.id == sourceId))
        .firstOrNull;
    final candidate = _MediaStats.selectedCandidatePair(reports, outbound?.values['transportId']);
    final elapsed = outbound != null && previous?.id == outbound.id ? (outbound.timestamp - previous!.timestamp) / 1000000 : 0.0;
    double? delta(String field) {
      if (elapsed <= 0) return null;
      final currentValue = _MediaStats.number(outbound?.values[field]);
      final previousValue = _MediaStats.number(previous?.values[field]);
      if (currentValue == null || previousValue == null || currentValue < previousValue) {
        return null;
      }
      return currentValue - previousValue;
    }

    final frames = delta('framesEncoded');
    final encodeTime = delta('totalEncodeTime');
    final availableBps = _MediaStats.number(candidate?.values['availableOutgoingBitrate']);
    return (
      captureFps: _MediaStats.number(source?.values['framesPerSecond']),
      encodedFps: _MediaStats.number(outbound?.values['framesPerSecond']) ?? (frames == null ? null : frames / elapsed),
      averageEncodeMs: frames != null && frames > 0 && encodeTime != null ? _MediaStats.number(encodeTime / frames * 1000) : null,
      availableOutgoingMbps: availableBps == null ? null : availableBps / 1000000,
      qualityLimitationReason: _MediaStats.qualityLimitation(outbound?.values['qualityLimitationReason']),
      encoderImplementation: _MediaStats.codecImplementation(outbound?.values['encoderImplementation']),
      powerEfficientEncoder: _MediaStats.boolean(outbound?.values['powerEfficientEncoder']),
    );
  }
}

/// Reads typed values from WebRTC reports and remote diagnostics.
abstract final class _MediaStats {
  /// Recognizes video reports across WebRTC statistics formats.
  static bool isVideo(StatsReport report) => (report.values['kind'] ?? report.values['mediaType']) == 'video';

  /// Locates the selected route for a specific transport when known.
  static StatsReport? selectedCandidatePair(List<StatsReport> reports, Object? transportId) {
    final pairId = reports
        .where((report) => report.type == 'transport' && (transportId == null || report.id == transportId))
        .map((report) => report.values['selectedCandidatePairId'])
        .whereType<String>()
        .firstOrNull;
    return reports
        .where(
          (report) =>
              report.type == 'candidate-pair' &&
              (pairId != null
                  ? report.id == pairId
                  : (transportId == null || report.values['transportId'] == transportId) &&
                        report.values['nominated'] == true &&
                        report.values['state'] == 'succeeded'),
        )
        .firstOrNull;
  }

  /// Latest round-trip time on the selected ICE path, in milliseconds.
  static double? roundTripMs(StatsReport? pair) {
    final seconds = number(pair?.values['currentRoundTripTime']);
    return seconds == null ? null : seconds * 1000;
  }

  /// Reports the protocol when both available ends agree.
  static String? candidateProtocol(List<StatsReport> reports, StatsReport? pair) {
    String? findProtocol({required bool local}) {
      final protocol = pairCandidate(reports, pair, local: local)?.values['protocol'];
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

  /// Finds the local or remote endpoint of a selected route.
  static StatsReport? pairCandidate(List<StatsReport> reports, StatsReport? pair, {required bool local}) {
    final id = pair?.values[local ? 'localCandidateId' : 'remoteCandidateId'];
    if (id == null) return null;
    final type = local ? 'local-candidate' : 'remote-candidate';
    return reports.where((report) => report.type == type && report.id == id).firstOrNull;
  }

  /// Accepts recognized encoder limitation reasons.
  static String? qualityLimitation(Object? value) => switch (value) {
    'none' || 'cpu' || 'bandwidth' || 'other' => value as String,
    _ => null,
  };

  /// Bounds printable codec details for display and transmission.
  static String? codecImplementation(Object? value) {
    if (value is! String) return null;
    final printable = value.replaceAll(RegExp(r'[^ -~]'), '').trim();
    if (printable.isEmpty) return null;
    return printable.substring(0, math.min(printable.length, 48));
  }

  /// Reads boolean measurements in native or text form.
  static bool? boolean(Object? value) => switch (value) {
    true || 'true' => true,
    false || 'false' => false,
    _ => null,
  };

  /// Reads finite nonnegative statistics in numeric or text form.
  static double? number(Object? value) {
    final number = switch (value) {
      num() => value.toDouble(),
      String() => double.tryParse(value),
      _ => null,
    };
    return number != null && number.isFinite && number >= 0 ? number : null;
  }
}
