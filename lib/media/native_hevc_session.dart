part of 'desktop_media.dart';

const _nativeHevcLabel = 'punk-native-hevc';
const _nativeHevcMarker = 'a=x-punk-native-hevc:1';
const _nativeHevcKeyframeRequest = '["native-hevc-keyframe"]';
const _nativeHevcBitrate = 20000000;
const _nativeHevcOpen = RTCDataChannelState.RTCDataChannelOpen;
const _directHevcTcpMarker = 'a=x-punk-direct-tcp:1';
const _directHevcTcpRequest = '["native-hevc-tcp-open"]';
const _directHevcTcpFallback = '["native-hevc-tcp-fallback"]';
const _directHevcTcpTicket = 'native-hevc-tcp-ticket';
final _directHevcTcpLine = RegExp(
  r'^a=x-punk-direct-tcp:1\r?(?:\n|$)',
  multiLine: true,
);

final _nativeHevcLine = RegExp(
  r'^a=x-punk-native-hevc:1(?: ([0-9]{1,4}) ([0-9]{1,4}) ([0-9]{1,3}))?\r?(?:\n|$)',
  multiLine: true,
);

String _addNativeHevcLine(
  String sdp,
  StreamProfile? profile, {
  required bool directTcp,
}) {
  final marker = profile == null
      ? _nativeHevcMarker
      : '$_nativeHevcMarker ${profile.width} ${profile.height} ${profile.fps}';
  return '${sdp.trimRight()}\r\n$marker\r\n'
      '${directTcp ? '$_directHevcTcpMarker\r\n' : ''}';
}

String _stripNativeHevcLines(String sdp) =>
    sdp.replaceAll(_nativeHevcLine, '').replaceAll(_directHevcTcpLine, '');

StreamProfile _readNativeHevcAnswer(String sdp) {
  final match = _nativeHevcLine.firstMatch(sdp);
  if (match == null || match[1] == null) {
    throw const FormatException('Хост не подтвердил нативный поток HEVC');
  }
  final profile = (
    width: int.parse(match[1]!),
    height: int.parse(match[2]!),
    fps: int.parse(match[3]!),
  );
  if (!isValidStreamProfile(profile) ||
      profile.width < 320 ||
      profile.height < 240) {
    throw const FormatException('Некорректный профиль нативного HEVC');
  }
  return profile;
}

final class _NativeHevcSender {
  _NativeHevcSender(this.source, this.profile, this.onError, {this.tcpServer});

  static const _controls = MacOsDesktopControls();
  final ScreenCaptureSource source;
  final StreamProfile profile;
  final void Function(Object, StackTrace) onError;
  final DirectHevcTcpServer? tcpServer;
  final _sampleClock = Stopwatch()..start();
  final _keyframeClock = Stopwatch();
  final _pending = NativeHevcFrameBuffer();
  RTCDataChannel? _wire;
  StreamSubscription<({Uint8List data, int timestampUs, bool keyFrame})>?
  _frames;
  Future<void>? _starting;
  Future<void>? _openingTcp;
  Future<void>? _sendingTcpTicket;
  Future<void>? _sending;
  DirectHevcTcpConnection? _tcp;
  bool _closed = false;
  bool _usingDataChannel = false;
  int _sequence = 0;
  int _encodedFrames = 0;

  void bind(RTCDataChannel wire, VoidCallback onClosed) {
    if (_closed || _wire != null) return;
    _wire = wire;
    wire.onDataChannelState = (state) {
      if (state == _nativeHevcOpen) {
        if (tcpServer == null || _usingDataChannel) _start();
      } else if (state == RTCDataChannelState.RTCDataChannelClosed &&
          !_closed) {
        onClosed();
      }
    };
    if (wire.state == _nativeHevcOpen &&
        (tcpServer == null || _usingDataChannel)) {
      _start();
    }
  }

  void useDataChannel() {
    if (tcpServer == null || _closed || _usingDataChannel) return;
    _usingDataChannel = true;
    _tcp = null;
    _pending.waitForKeyFrame();
    unawaited(tcpServer!.close());
    if (_wire?.state == _nativeHevcOpen) _start();
    requestKeyFrame();
  }

  void openDirectTcp(RTCDataChannel control) {
    final server = tcpServer;
    if (server == null || _closed || _usingDataChannel || _tcp != null) return;
    _openingTcp ??= _waitForDirectTcp(server)
        .catchError((Object error, StackTrace stack) {
          if (!_closed && !_usingDataChannel) onError(error, stack);
        });
    _sendingTcpTicket ??= control
        .send(
          RTCDataChannelMessage(
            jsonEncode([
              _directHevcTcpTicket,
              server.port,
              base64Url.encode(server.key),
            ]),
          ),
        )
        .catchError((Object error, StackTrace stack) {
          if (!_closed) onError(error, stack);
        })
        .whenComplete(() => _sendingTcpTicket = null);
  }

  Future<void> _waitForDirectTcp(DirectHevcTcpServer server) async {
    final connection = await server.accepted;
    if (_closed || _usingDataChannel) return;
    _tcp = connection;
    unawaited(
      connection.waitForViewerDisconnect().catchError((
        Object error,
        StackTrace stack,
      ) {
        if (!_closed && !_usingDataChannel) onError(error, stack);
      }),
    );
    _start();
  }

  void _start() {
    _starting ??= _startCapture().catchError((Object error, StackTrace stack) {
      if (!_closed) onError(error, stack);
    });
  }

  Future<void> _startCapture() async {
    _frames = _controls.nativeHevcFrames.listen(
      (frame) => _sendFrame((
        sequence: ++_sequence,
        timestampUs: frame.timestampUs,
        keyFrame: frame.keyFrame,
        data: frame.data,
      )),
      onError: (Object error, StackTrace stack) {
        if (!_closed) onError(error, stack);
      },
    );
    await _controls.startNativeHevcCapture(
      sourceId: source.sourceId,
      width: profile.width,
      height: profile.height,
      fps: profile.fps,
      bitrate: profile.fps > 60
          ? _nativeHevcBitrate * profile.fps ~/ 60
          : _nativeHevcBitrate,
    );
  }

  void _sendFrame(NativeHevcFrame frame) {
    final wire = _wire;
    final tcp = _tcp;
    if (_closed ||
        (tcp == null && (wire == null || wire.state != _nativeHevcOpen))) {
      return;
    }
    _encodedFrames++;
    if (frame.data.length > maxNativeHevcFrameBytes || frame.data.isEmpty) {
      _pending.waitForKeyFrame();
    } else {
      _pending.add(frame);
    }
    if (_pending.needsKeyFrame) requestKeyFrame();
    if (_pending.isNotEmpty) _scheduleSend();
  }

  void _scheduleSend() {
    _sending ??= _drainSender().whenComplete(() {
      _sending = null;
      if (!_closed && _pending.isNotEmpty) _scheduleSend();
    });
  }

  Future<void> _drainSender() async {
    while (!_closed && _pending.isNotEmpty) {
      final tcp = _tcp;
      final frame = _pending.removeFirst();
      try {
        if (tcp != null) {
          await tcp.send(frame);
        } else if (_wire case final wire? when wire.state == _nativeHevcOpen) {
          await _sendPackets(wire, frame);
        } else {
          _pending.waitForKeyFrame();
        }
      } catch (error, stack) {
        if (_closed) return;
        if (tcp != null && _usingDataChannel) continue;
        _pending.waitForKeyFrame();
        onError(error, stack);
        return;
      }
    }
  }

  Future<void> _sendPackets(RTCDataChannel wire, NativeHevcFrame frame) async {
    bool isOpen() => !_closed && wire.state == _nativeHevcOpen;
    final ready = await waitForNativeHevcSendWindow(
      bufferedAmount: wire.getBufferedAmount,
      isOpen: isOpen,
      budget: Duration(microseconds: math.min(32000, 2000000 ~/ profile.fps)),
    );
    if (!ready) {
      if (!isOpen()) return;
      _pending.waitForKeyFrame();
      requestKeyFrame();
      return;
    }
    for (final packet in nativeHevcPackets(frame)) {
      if (_closed) return;
      await wire.send(RTCDataChannelMessage.fromBinary(packet));
    }
  }

  void requestKeyFrame() {
    if (_closed ||
        _starting == null ||
        (_keyframeClock.isRunning &&
            _keyframeClock.elapsedMilliseconds < 250)) {
      return;
    }
    _keyframeClock
      ..reset()
      ..start();
    unawaited(
      _controls.requestNativeHevcKeyframe().catchError((
        Object error,
        StackTrace stack,
      ) {
        if (!_closed) onError(error, stack);
      }),
    );
  }

  double readEncodedFps() {
    final elapsed = math.max(1, _sampleClock.elapsedMicroseconds);
    final fps = _encodedFrames * 1000000 / elapsed;
    _encodedFrames = 0;
    _sampleClock.reset();
    return fps;
  }

  Future<void> close() async {
    _closed = true;
    _pending.waitForKeyFrame();
    _wire?.onDataChannelState = null;
    await tcpServer?.close();
    await _openingTcp;
    await _sendingTcpTicket;
    if (_starting == null) return;
    await _starting;
    try {
      await _controls.stopNativeHevcCapture();
    } finally {
      await _frames?.cancel();
      await _sending;
    }
  }
}

final class _NativeHevcReceiver {
  _NativeHevcReceiver({
    required this.profile,
    required this.textureId,
    required this.wire,
    required this.directTcpAddress,
    required bool traceCadence,
    required this.sendKeyFrameRequest,
    required this.onDirectTcpFailure,
    required this.onFirstFrame,
    required this.onError,
  }) : _benchmark = traceCadence ? _NativeHevcBenchmark() : null {
    _usingDataChannel = directTcpAddress == null;
    wire.onMessage = (message) {
      if (!message.isBinary || _closed || !_usingDataChannel) return;
      if (_assembler.push(message.binary) case final frame?) {
        _receiveFrame(frame);
      }
    };
    _keyframeTimer = Timer.periodic(const Duration(milliseconds: 350), (_) {
      if (!_hasPicture || _assembler.isIncomplete) requestKeyFrame();
    });
  }

  static const _controls = WindowsDesktopControls();
  final StreamProfile profile;
  final int textureId;
  final RTCDataChannel wire;
  final InternetAddress? directTcpAddress;
  final VoidCallback sendKeyFrameRequest;
  final VoidCallback onDirectTcpFailure;
  final VoidCallback onFirstFrame;
  final void Function(Object, StackTrace) onError;
  final _assembler = NativeHevcAssembler();
  final _sampleClock = Stopwatch()..start();
  final _keyframeClock = Stopwatch();
  final _pending = NativeHevcFrameBuffer();
  final _NativeHevcBenchmark? _benchmark;
  late final Timer _keyframeTimer;
  Future<void>? _decodeTask;
  Future<void>? _openingTcp;
  DirectHevcTcpConnection? _tcp;
  StreamSubscription<NativeHevcFrame>? _tcpFrames;
  int? _lastSubmitted;
  bool _closed = false;
  late bool _usingDataChannel;
  bool _hasPicture = false;
  int _displayedFrames = 0;
  int _receivedBytes = 0;
  int _decodeUs = 0;

  void connectDirectTcp(int port, Uint8List key) {
    final address = directTcpAddress;
    if (address == null || _closed || _usingDataChannel) return;
    _openingTcp ??= _connectDirectTcp(address, port, key).catchError((
      Object error,
      StackTrace stack,
    ) {
      if (!_closed && !_usingDataChannel) onDirectTcpFailure();
    });
  }

  void useDataChannel() {
    if (_closed || _usingDataChannel) return;
    _usingDataChannel = true;
    _pending.waitForKeyFrame();
    _lastSubmitted = null;
    final connection = _tcp;
    _tcp = null;
    if (connection != null) unawaited(connection.close());
  }

  Future<void> _connectDirectTcp(
    InternetAddress address,
    int port,
    Uint8List key,
  ) async {
    final connection = await DirectHevcTcpConnection.connect(
      address,
      port,
      key,
    );
    if (_closed || _usingDataChannel) {
      await connection.close();
      return;
    }
    _tcp = connection;
    _tcpFrames = connection.frames.listen(
      (frame) {
        if (!_usingDataChannel) _receiveFrame(frame);
      },
      onError: (Object error, StackTrace stack) {
        if (!_closed && !_usingDataChannel) onDirectTcpFailure();
      },
      onDone: () {
        if (!_closed && !_usingDataChannel) onDirectTcpFailure();
      },
    );
  }

  void _receiveFrame(NativeHevcFrame frame) {
    if (_closed) return;
    _receivedBytes += frame.data.length;
    final discarded = _pending.add(frame);
    _benchmark?.receive(frame, replacedPending: discarded);
    if (_pending.needsKeyFrame) requestKeyFrame();
    if (_pending.isNotEmpty) _scheduleDecode();
  }

  void _scheduleDecode() {
    _decodeTask ??= _drain().whenComplete(() {
      _decodeTask = null;
      if (!_closed && _pending.isNotEmpty) _scheduleDecode();
    });
  }

  void requestKeyFrame() {
    if (_closed ||
        (_keyframeClock.isRunning &&
            _keyframeClock.elapsedMilliseconds < 250)) {
      return;
    }
    _keyframeClock
      ..reset()
      ..start();
    sendKeyFrameRequest();
  }

  Future<void> _drain() async {
    while (!_closed && _pending.isNotEmpty) {
      final frame = _pending.removeFirst();
      final previous = _lastSubmitted;
      if (!frame.keyFrame &&
          (previous == null || frame.sequence != previous + 1)) {
        requestKeyFrame();
        continue;
      }
      try {
        final decode = Stopwatch()..start();
        final presented = await _controls.pushNativeHevcFrame(
          textureId: textureId,
          data: frame.data,
          timestampUs: frame.timestampUs,
          keyFrame: frame.keyFrame,
        );
        if (_closed) return;
        _lastSubmitted = frame.sequence;
        if (!presented) continue;
        _displayedFrames++;
        _decodeUs += decode.elapsedMicroseconds;
        _benchmark?.textureReady(frame.sequence);
        if (!_hasPicture) {
          _hasPicture = true;
          onFirstFrame();
        }
      } on PlatformException catch (error, stack) {
        if (_closed) return;
        if (error.code != 'windows_native_hevc_busy' &&
            error.code != 'windows_native_hevc_keyframe') {
          _pending.waitForKeyFrame();
          onError(error, stack);
          return;
        }
        _lastSubmitted = null;
        requestKeyFrame();
      } catch (error, stack) {
        _pending.waitForKeyFrame();
        if (!_closed) onError(error, stack);
        return;
      }
    }
  }

  Map<String, Object>? readBenchmarkCadence() =>
      _benchmark?.takeSample(profile.fps);

  StreamDiagnostics readStats(
    List<StatsReport> reports,
    HostStreamDiagnostics? host,
  ) {
    final elapsed = math.max(1, _sampleClock.elapsedMicroseconds);
    final candidate = _selectedCandidatePair(reports, null);
    final roundTrip = _stat(candidate?.values['currentRoundTripTime']);
    final sample = (
      width: profile.width,
      height: profile.height,
      fps: _displayedFrames * 1000000 / elapsed,
      bitrateMbps: _receivedBytes * 8 / elapsed,
      jitterMs: null,
      jitterBufferMs: null,
      averageDecodeMs: _displayedFrames == 0
          ? null
          : _decodeUs / _displayedFrames / 1000,
      decoderImplementation: 'D3D11VA',
      droppedFrames: null,
      keyFramesDecoded: null,
      freezeCount: null,
      codec: 'HEVC Native',
      packetLossPercent: null,
      roundTripMs: roundTrip == null ? null : roundTrip * 1000,
      candidateProtocol: _tcp != null
          ? 'tcp-direct'
          : _candidateProtocol(reports, candidate),
      stalled: false,
      host: host,
    );
    _sampleClock.reset();
    _displayedFrames = 0;
    _receivedBytes = 0;
    _decodeUs = 0;
    return sample;
  }

  Future<void> close() async {
    _closed = true;
    _keyframeTimer.cancel();
    wire.onMessage = null;
    _pending.waitForKeyFrame();
    try {
      await _tcp?.close();
      await _tcpFrames?.cancel();
      await _openingTcp;
      await _decodeTask;
    } finally {
      await _controls.closeNativeHevcDecoder(textureId);
    }
  }
}

/// Timing metadata for a single viewer. Only allocated for an opted-in trace.
final class _NativeHevcBenchmark {
  static const _sampleCapacity = 512;

  final _clock = Stopwatch()..start();
  var _received = <Map<String, int>>[];
  var _textures = <Map<String, int>>[];
  var _previousSequence = 0;
  var _missingSequences = 0;
  var _replacedPending = 0;
  var _unrecordedEvents = 0;

  void receive(NativeHevcFrame frame, {required int replacedPending}) {
    if (_previousSequence > 0 && frame.sequence > _previousSequence) {
      _missingSequences += frame.sequence - _previousSequence - 1;
    }
    _previousSequence = math.max(_previousSequence, frame.sequence);
    _replacedPending += replacedPending;
    if (_received.length == _sampleCapacity) {
      _unrecordedEvents++;
      return;
    }
    _received.add({
      'sequence': frame.sequence,
      'sourceUs': frame.timestampUs,
      'receivedUs': _clock.elapsedMicroseconds,
    });
  }

  void textureReady(int sequence) {
    if (_textures.length == _sampleCapacity) {
      _unrecordedEvents++;
      return;
    }
    _textures.add({
      'sequence': sequence,
      'readyUs': _clock.elapsedMicroseconds,
    });
  }

  Map<String, Object> takeSample(int targetFps) {
    final sample = <String, Object>{
      'targetFps': targetFps,
      'received': _received,
      'textures': _textures,
      'missingSequences': _missingSequences,
      'replacedPending': _replacedPending,
      'unrecordedEvents': _unrecordedEvents,
    };
    _received = [];
    _textures = [];
    _missingSequences = 0;
    _replacedPending = 0;
    _unrecordedEvents = 0;
    return sample;
  }
}
