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
    required this._benchmark,
    required this.sendKeyFrameRequest,
    required this.onDirectTcpFailure,
    required this.onFirstFrame,
    required this.onError,
  }) {
    _assembler = NativeHevcAssembler(onFirstFragment: _benchmark?.fragment);
    _pending = NativeHevcFrameBuffer.viewer(
      profile.fps,
      nowUs: _benchmark?.now,
    );
    _usingDataChannel = directTcpAddress == null;
    _benchmark?.event(
      'receiverStart',
      _usingDataChannel ? 'dataChannel' : 'tcpRequested',
    );
    wire.onMessage = (message) {
      if (!message.isBinary || _closed || !_usingDataChannel) return;
      if (_assembler.push(message.binary) case final frame?) {
        _receiveFrame(frame);
      }
    };
    int? previousPartial;
    _keyframeTimer = Timer.periodic(const Duration(milliseconds: 350), (_) {
      final partial = _assembler.partialSequence;
      // An in-flight fragment at a single timer tick is not proof of loss.
      if (!_hasPicture || (partial != null && partial == previousPartial)) {
        requestKeyFrame(partial != null ? 'incomplete' : 'noPicture', partial);
      }
      previousPartial = partial;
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
  late final NativeHevcAssembler _assembler;
  final _sampleClock = Stopwatch()..start();
  final _keyframeClock = Stopwatch();
  late final NativeHevcFrameBuffer _pending;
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
    _benchmark?.interrupt('tcpFallback', _pending);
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
    _benchmark?.event('tcpConnected', 'authenticated');
    _tcpFrames = connection
        .readFrames(nowUs: _benchmark?.now, onHeader: _benchmark?.fragment)
        .listen(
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
    _benchmark?.receive(frame, _usingDataChannel);
    final queued = _benchmark == null
        ? null
        : _pending.pendingSequences.toList();
    final discarded = _pending.add(frame);
    if (discarded > 0) _benchmark?.overflow(frame.sequence, queued!);
    if (_pending.needsKeyFrame) {
      final reason = discarded > 0 ? 'queueOverflow' : 'waitingForKeyFrame';
      _benchmark?.finish(frame.sequence, false, reason);
      requestKeyFrame(reason, frame.sequence);
    }
    if (_pending.isNotEmpty) _scheduleDecode();
  }

  void _scheduleDecode() {
    _decodeTask ??= _drain().whenComplete(() {
      _decodeTask = null;
      if (!_closed && _pending.isNotEmpty) _scheduleDecode();
    });
  }

  void requestKeyFrame(String reason, int? sequence) {
    if (_closed) return;
    if (_keyframeClock.isRunning && _keyframeClock.elapsedMilliseconds < 250) {
      _benchmark?.event('keyFrameThrottled', reason, sequence);
      return;
    }
    _keyframeClock
      ..reset()
      ..start();
    _benchmark?.event('keyFrameRequest', reason, sequence);
    sendKeyFrameRequest();
  }

  Future<void> _drain() async {
    while (!_closed && _pending.isNotEmpty) {
      final frame = _pending.removeFirst();
      final previous = _lastSubmitted;
      if (!frame.keyFrame &&
          (previous == null || frame.sequence != previous + 1)) {
        final reason = previous == null ? 'noReference' : 'sequenceGap';
        _benchmark?.finish(frame.sequence, false, reason);
        requestKeyFrame(reason, frame.sequence);
        continue;
      }
      try {
        _benchmark?.startDecode(frame.sequence);
        final decode = Stopwatch()..start();
        final presented = await _controls.pushNativeHevcFrame(
          textureId: textureId,
          data: frame.data,
          timestampUs: frame.timestampUs,
          keyFrame: frame.keyFrame,
          traceSequence: _benchmark == null ? null : frame.sequence,
        );
        _benchmark?.finish(
          frame.sequence,
          presented,
          presented ? null : 'buffered',
        );
        if (_closed) return;
        _lastSubmitted = frame.sequence;
        if (!presented) continue;
        _displayedFrames++;
        _decodeUs += decode.elapsedMicroseconds;
        if (!_hasPicture) {
          _hasPicture = true;
          onFirstFrame();
        }
      } on PlatformException catch (error, stack) {
        _benchmark?.finish(frame.sequence, false, error.code);
        if (error.code == 'windows_native_hevc_busy') {
          _benchmark?.event('queueOverflow', 'decoder', frame.sequence);
        }
        if (_closed) return;
        if (error.code != 'windows_native_hevc_busy' &&
            error.code != 'windows_native_hevc_keyframe') {
          _benchmark?.interrupt('decoderError', _pending);
          _pending.waitForKeyFrame();
          onError(error, stack);
          return;
        }
        _lastSubmitted = null;
        requestKeyFrame(error.code, frame.sequence);
      } catch (error, stack) {
        _benchmark?.finish(frame.sequence, false, error.runtimeType.toString());
        _benchmark?.interrupt('decoderException', _pending);
        _pending.waitForKeyFrame();
        if (!_closed) onError(error, stack);
        return;
      }
    }
  }

  Future<Map<String, Object>?> readBenchmarkCadence() async {
    final trace = _benchmark;
    if (trace == null) return null;
    Int64List? batch;
    try {
      batch = await _controls.takeNativeHevcTrace(textureId);
    } on PlatformException catch (error) {
      trace.event('traceError', error.code);
    }
    return trace.takeSample(profile.fps, batch);
  }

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

  Future<void> close({Future<void> Function()? flushTrace}) async {
    _closed = true;
    _keyframeTimer.cancel();
    wire.onMessage = null;
    _benchmark?.interrupt('closed', _pending);
    _pending.waitForKeyFrame();
    try {
      await _tcp?.close();
      await _tcpFrames?.cancel();
      await _openingTcp;
      await _decodeTask;
    } finally {
      await flushTrace?.call();
      await _controls.closeNativeHevcDecoder(textureId);
    }
  }
}

/// Metadata only. All Windows timestamps use the decoder's monotonic QPC clock.
/// A submission can complete in a later batch than its assembled frame.
final class _NativeHevcBenchmark {
  static final _qpc = ffi.DynamicLibrary.open('punk_windows_plugin.dll')
      .lookupFunction<ffi.Int64 Function(), int Function()>(
        'PunkTraceNowUs',
        isLeaf: true,
      );
  static const _capacity = 2048;
  final sessionUs = _qpc();
  int now() => _qpc();

  var _received = <Map<String, Object>>[];
  var _textures = <Map<String, int>>[];
  var _outcomes = <Map<String, Object?>>[];
  var _events = <Map<String, Object>>[];
  var _previousSequence = 0;
  var _missingSequences = 0;
  var _replacedPending = 0;
  var _lost = 0;
  int? _decodingUs;
  ({int sequence, int size, bool keyFrame, int firstUs})? _partial;

  void event(String type, String reason, [int? sequence]) {
    if (_events.length >= _capacity) {
      _lost++;
      return;
    }
    _events.add({
      'type': type,
      'reason': reason,
      'atUs': now(),
      'sequence': ?sequence,
    });
  }

  void fragment(int sequence, int size, bool keyFrame, [int? firstUs]) {
    final at = firstUs ?? now();
    _discardPartial('superseded');
    _partial = (
      sequence: sequence,
      size: size,
      keyFrame: keyFrame,
      firstUs: at,
    );
  }

  void _discardPartial(String reason) {
    final part = _partial;
    if (part == null) return;
    _partial = null;
    if (_events.length >= _capacity) {
      _lost++;
      return;
    }
    _events.add({
      'type': 'incomplete',
      'reason': reason,
      'atUs': now(),
      'sequence': part.sequence,
      'bytes': part.size,
      'keyFrame': part.keyFrame,
      'firstFragmentUs': part.firstUs,
      'presented': false,
    });
  }

  void interrupt(String reason, NativeHevcFrameBuffer queue) {
    event('interrupt', reason);
    _discardPartial(reason);
    for (final sequence in queue.pendingSequences) {
      finish(sequence, false, reason);
    }
  }

  void overflow(int sequence, List<int> discarded) {
    event('queueOverflow', 'pending', sequence);
    _replacedPending += discarded.length;
    for (final dropped in discarded) {
      finish(dropped, false, 'queueOverflow');
    }
  }

  void receive(NativeHevcFrame frame, bool usingDataChannel) {
    final at = now();
    final first = _partial?.firstUs;
    _partial = null;
    if (_previousSequence > 0 && frame.sequence > _previousSequence) {
      _missingSequences += frame.sequence - _previousSequence - 1;
    }
    _previousSequence = math.max(_previousSequence, frame.sequence);
    if (_received.length >= _capacity) {
      _lost++;
      return;
    }
    _received.add({
      'sequence': frame.sequence,
      'sourceUs': frame.timestampUs,
      'receivedUs': at,
      'firstFragmentUs': ?first,
      'bytes': frame.data.length,
      'keyFrame': frame.keyFrame,
      'transport': usingDataChannel ? 'dataChannel' : 'tcp',
    });
  }

  int? _decoding;
  void startDecode(int sequence) {
    _decoding = sequence;
    _decodingUs = now();
  }

  void finish(int sequence, bool presented, String? reason) {
    final at = now();
    final started = sequence == _decoding ? _decodingUs : null;
    if (started != null) {
      _decoding = null;
      _decodingUs = null;
    }
    if (_outcomes.length >= _capacity) {
      _lost++;
      return;
    }
    _outcomes.add({
      'sequence': sequence,
      'decodeStartUs': started,
      'decodeEndUs': started == null ? null : at,
      'presented': presented,
      'reason': ?reason,
      'atUs': at,
    });
    if (presented) _textures.add({'sequence': sequence, 'readyUs': at});
  }

  Map<String, Object> takeSample(int targetFps, Int64List? batch) {
    final native = <Map<String, int>>[];
    final reads = <Map<String, Object>>[];
    var unique = 0;
    // See NativeHevcDecoder::State::RecordDecode and ReadTexture. Final word
    // counts native events lost when the stats poll is delayed.
    if (batch != null && batch.isNotEmpty) {
      _lost += batch.last;
      for (var i = 0; i < batch.length - 1;) {
        if (batch[i++] == 1) {
          native.add({
            'sequence': batch[i++],
            'startUs': batch[i++],
            'endUs': batch[i++],
            'processInputUs': batch[i++],
            'drainUs': batch[i++],
            'convertTextureUs': batch[i++],
            'gpuWaitUs': batch[i++],
            'outputs': batch[i++],
            'outputSequence': batch[i++],
            'textureId': batch[i++],
          });
        } else {
          reads.add({
            'readUs': batch[i++],
            'textureId': batch[i++],
            'sequence': batch[i++],
            'unique': batch[i++] == 1,
          });
          if (reads.last['unique'] == true) unique++;
        }
      }
    }
    final sample = <String, Object>{
      'sessionUs': sessionUs,
      'sampleUs': now(),
      'clock': 'QPC-us',
      'targetFps': targetFps,
      'received': _received,
      'textures': _textures,
      'outcomes': _outcomes,
      'events': _events,
      'native': native,
      'reads': reads,
      'uniqueTexturesRead': unique,
      'missingSequences': _missingSequences,
      'replacedPending': _replacedPending,
      'unrecordedEvents': _lost,
    };
    _received = [];
    _textures = [];
    _outcomes = [];
    _events = [];
    _missingSequences = 0;
    _replacedPending = 0;
    _lost = 0;
    return sample;
  }
}
