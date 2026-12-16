part of 'desktop_media.dart';

/// WebRTC channel label for compressed video.
const _nativeHevcLabel = 'punk-native-hevc';

/// SDP capability for native encoding.
const _nativeHevcMarker = 'a=x-punk-native-hevc:1';

/// Control message requesting a new decoding reference.
const _nativeHevcKeyframeRequest = '["native-hevc-keyframe"]';

/// Requested encoder bitrate in bits per second.
const _nativeHevcBitrate = 20000000;

/// Channel state that permits frame delivery.
const _nativeHevcOpen = RTCDataChannelState.RTCDataChannelOpen;

/// SDP capability for direct video transport.
const _directHevcTcpMarker = 'a=x-punk-direct-tcp:1';

/// Control message requesting a TCP endpoint.
const _directHevcTcpRequest = '["native-hevc-tcp-open"]';

/// Control message switching video back to WebRTC.
const _directHevcTcpFallback = '["native-hevc-tcp-fallback"]';

/// Control message tag for TCP connection credentials.
const _directHevcTcpTicket = 'native-hevc-tcp-ticket';

/// Native stream parameters carried alongside WebRTC descriptions.
abstract final class _HevcDescription {
  /// Matches the direct transport capability line.
  static final directTcp = RegExp(r'^a=x-punk-direct-tcp:1\r?(?:\n|$)', multiLine: true);

  /// Matches the native capability and optional video profile.
  static final nativeHevc = RegExp(r'^a=x-punk-native-hevc:1(?: ([0-9]{1,4}) ([0-9]{1,4}) ([0-9]{1,3}))?\r?(?:\n|$)', multiLine: true);

  /// Advertises the supported transport and optional encoding profile.
  static String append(String sdp, StreamProfile? profile, {required bool directTcp}) {
    final marker = profile == null ? _nativeHevcMarker : '$_nativeHevcMarker ${profile.width} ${profile.height} ${profile.fps}';
    return '${sdp.trimRight()}\r\n$marker\r\n'
        '${directTcp ? '$_directHevcTcpMarker\r\n' : ''}';
  }

  /// Removes application capabilities before passing SDP to WebRTC.
  static String strip(String sdp) => sdp.replaceAll(nativeHevc, '').replaceAll(directTcp, '');

  /// Reads the confirmed profile and rejects missing or invalid dimensions.
  static StreamProfile readAnswer(String sdp) {
    final match = nativeHevc.firstMatch(sdp);
    if (match == null || match[1] == null) {
      throw const FormatException('The host did not confirm native HEVC');
    }
    final profile = (width: int.parse(match[1]!), height: int.parse(match[2]!), fps: int.parse(match[3]!));
    if (!StreamGeometry.isValidProfile(profile) || profile.width < 320 || profile.height < 240) {
      throw const FormatException('Invalid native HEVC profile');
    }
    return profile;
  }
}

/// Delivers captured access units over the negotiated transport.
final class _NativeHevcSender {
  _NativeHevcSender(this._controls, this.source, this.profile, this.onError, {this.tcpServer});

  /// Host capture and encoder controls.
  final NativeHevcCapture _controls;

  /// Encoder family used for the current session.
  String get encoder => _controls.encoder;

  /// Desktop selected for capture.
  final ScreenCaptureSource source;

  /// Requested frame dimensions and rate.
  final StreamProfile profile;

  /// Reports a terminal capture or delivery failure.
  final void Function(Object, StackTrace) onError;

  /// Optional listener for a direct viewer connection.
  final DirectHevcTcpServer? tcpServer;

  /// Elapsed time in the encoder sampling interval.
  final _sampleClock = Stopwatch()..start();

  /// Time since the previous keyframe request.
  final _keyframeClock = Stopwatch();

  /// Encoded frames awaiting transport.
  late final _pending = NativeHevcFrameBuffer(profile.fps);

  /// Bytes submitted since the last native SCTP queue measurement.
  int _unmeasuredBytes = 0;

  /// WebRTC fallback channel.
  RTCDataChannel? _wire;

  /// Subscription to encoded access units.
  StreamSubscription<({Uint8List data, int timestampUs, bool keyFrame})>? _frames;

  /// Shared capture startup operation.
  Future<void>? _starting;

  /// Connection attempt for the direct path.
  Future<void>? _openingTcp;

  /// Pending delivery of connection credentials.
  Future<void>? _sendingTcpTicket;

  /// Active send operation awaited during shutdown.
  Future<void>? _sending;

  /// Authenticated direct transport.
  DirectHevcTcpConnection? _tcp;

  /// Whether shutdown has started.
  bool _closed = false;

  /// Whether the viewer selected WebRTC fallback.
  bool _usingDataChannel = false;

  /// Frame counter for detecting delivery gaps.
  int _sequence = 0;

  /// Encoded frames in the current sample.
  int _encodedFrames = 0;

  /// Attaches the channel and starts capture when the selected transport is ready.
  void bind(RTCDataChannel wire, VoidCallback onClosed) {
    if (_closed || _wire != null) return;
    _wire = wire;
    wire.onDataChannelState = (state) {
      if (state == _nativeHevcOpen) {
        if (tcpServer == null || _usingDataChannel) _start();
      } else if (state == RTCDataChannelState.RTCDataChannelClosed && !_closed) {
        onClosed();
      }
    };
    if (wire.state == _nativeHevcOpen && (tcpServer == null || _usingDataChannel)) {
      _start();
    }
  }

  /// Switches delivery to the WebRTC data channel.
  void useDataChannel() {
    if (tcpServer == null || _closed || _usingDataChannel) return;
    _usingDataChannel = true;
    _tcp = null;
    _pending.waitForKeyFrame();
    unawaited(tcpServer!.close());
    if (_wire?.state == _nativeHevcOpen) _start();
    requestKeyFrame();
  }

  /// Offers direct connection credentials to the viewer.
  void openDirectTcp(RTCDataChannel control) {
    final server = tcpServer;
    if (server == null || _closed || _usingDataChannel || _tcp != null) return;
    _openingTcp ??= _waitForDirectTcp(server).catchError((Object error, StackTrace stack) {
      if (!_closed && !_usingDataChannel) onError(error, stack);
    });
    _sendingTcpTicket ??= control
        .send(RTCDataChannelMessage(jsonEncode([_directHevcTcpTicket, server.port, base64Url.encode(server.key)])))
        .catchError((Object error, StackTrace stack) {
          if (!_closed) onError(error, stack);
        })
        .whenComplete(() => _sendingTcpTicket = null);
  }

  /// Starts capture after the viewer authenticates.
  Future<void> _waitForDirectTcp(DirectHevcTcpServer server) async {
    final connection = await server.accepted;
    if (_closed || _usingDataChannel) return;
    _tcp = connection;
    unawaited(
      connection.waitForViewerDisconnect().catchError((Object error, StackTrace stack) {
        if (!_closed && !_usingDataChannel) onError(error, stack);
      }),
    );
    _start();
  }

  /// Starts capture once and reports startup failures.
  void _start() {
    _starting ??= _startCapture().catchError((Object error, StackTrace stack) {
      if (!_closed) onError(error, stack);
    });
  }

  /// Subscribes to encoded frames and enables native capture.
  Future<void> _startCapture() async {
    _frames = _controls.nativeHevcFrames.listen(
      (frame) => _sendFrame((sequence: ++_sequence, timestampUs: frame.timestampUs, keyFrame: frame.keyFrame, data: frame.data)),
      onError: (Object error, StackTrace stack) {
        if (!_closed) onError(error, stack);
      },
    );
    await _controls.startNativeHevcCapture(
      sourceId: source.sourceId,
      width: profile.width,
      height: profile.height,
      fps: profile.fps,
      bitrate: profile.fps > 60 ? _nativeHevcBitrate * profile.fps ~/ 60 : _nativeHevcBitrate,
    );
  }

  /// Queues an encoded frame for delivery.
  void _sendFrame(NativeHevcFrame frame) {
    final wire = _wire;
    final tcp = _tcp;
    if (_closed || (tcp == null && (wire == null || wire.state != _nativeHevcOpen))) {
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

  /// Keeps at most one sender active.
  void _scheduleSend() {
    _sending ??= _drainSender().whenComplete(() {
      _sending = null;
      if (!_closed && _pending.isNotEmpty) _scheduleSend();
    });
  }

  /// Sends queued frames until the buffer empties or the session closes.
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

  /// Sends a fragmented access unit on the data channel.
  Future<void> _sendPackets(RTCDataChannel wire, NativeHevcFrame frame) async {
    bool isOpen() => !_closed && wire.state == _nativeHevcOpen;
    // Tiny delta frames need no extra platform round trip while the channel
    // reports capacity. Bound the amount sent between independent checks.
    _unmeasuredBytes += frame.data.length;
    if (_unmeasuredBytes >= 64 * 1024 || (wire.bufferedAmount ?? 0) > 64 * 1024) {
      _unmeasuredBytes = 0;
      final ready = await NativeHevcWire.waitForSendWindow(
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
    }
    // Submit small dependent frames together in channel order when the
    // platform thread delivers several capture events in a single turn.
    final burst = <Future<void>>[];
    void send(Uint8List packet) => burst.add(wire.send(RTCDataChannelMessage.fromBinary(packet)));
    for (final packet in NativeHevcWire.packets(frame)) {
      send(packet);
      if (burst.length == 3) {
        await Future.wait(burst);
        burst.clear();
        if (!isOpen()) return;
      }
    }
    while (burst.length < 3 && _pending.isNotEmpty && _pending.firstBytes < 16 * 1024 && _unmeasuredBytes < 48 * 1024) {
      final next = _pending.removeFirst();
      _unmeasuredBytes += next.data.length;
      send(NativeHevcWire.packets(next).single);
    }
    await Future.wait(burst);
  }

  /// Requests a fresh reference frame subject to the rate limit.
  void requestKeyFrame() {
    if (_closed || _starting == null || (_keyframeClock.isRunning && _keyframeClock.elapsedMilliseconds < 250)) {
      return;
    }
    _keyframeClock
      ..reset()
      ..start();
    unawaited(
      _controls.requestNativeHevcKeyframe().catchError((Object error, StackTrace stack) {
        if (!_closed) onError(error, stack);
      }),
    );
  }

  /// Reads the host clock only for viewers that support frame timing.
  Future<int?> readClockUs() async {
    try {
      return await _controls.nativeHevcClockUs();
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Returns encoded frames per second and resets the sampling interval.
  double readEncodedFps() {
    final elapsed = math.max(1, _sampleClock.elapsedMicroseconds);
    final fps = _encodedFrames * 1000000 / elapsed;
    _encodedFrames = 0;
    _sampleClock.reset();
    return fps;
  }

  /// Stops capture and waits for pending transport work.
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

/// Feeds encoded video to the native decoder and tracks presentation.
final class _NativeHevcReceiver {
  _NativeHevcReceiver({
    required this.profile,
    required this.textureId,
    required this._controls,
    required this.wire,
    required this.directTcpAddress,
    required this._benchmark,
    required this.sendKeyFrameRequest,
    required this.onDirectTcpFailure,
    required this.onFirstFrame,
    required this.onError,
  }) {
    _assembler = NativeHevcAssembler(onFirstFragment: _benchmark?.fragment);
    _pending = NativeHevcFrameBuffer(
      profile.fps,
      nowUs: _benchmark?.now,
      allowSmallBursts: defaultTargetPlatform == TargetPlatform.linux && directTcpAddress != null,
    );
    _usingDataChannel = directTcpAddress == null;
    _benchmark?.event('receiverStart', _usingDataChannel ? 'dataChannel' : 'tcpRequested');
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

  /// Viewer decoder and texture controls.
  final NativeHevcDecoder _controls;

  /// Time base shared across statistics intervals and transport changes.
  final _viewerClock = Stopwatch()..start();

  /// Frame arrival timings in the viewer clock domain.
  late final delivery = FrameDelivery(() => _viewerClock.elapsedMicroseconds);

  /// Negotiated dimensions and frame rate.
  final StreamProfile profile;

  /// Flutter texture for decoded video.
  final int textureId;

  /// Channel for fragmented access units.
  final RTCDataChannel wire;

  /// Host address eligible for a direct connection.
  final InternetAddress? directTcpAddress;

  /// Asks the host to send a new reference frame.
  final VoidCallback sendKeyFrameRequest;

  /// Requests fallback when the direct path fails.
  final VoidCallback onDirectTcpFailure;

  /// Signals that the first picture is available.
  final VoidCallback onFirstFrame;

  /// Reports a terminal receiver failure.
  final void Function(Object, StackTrace) onError;

  /// Reconstructs access units from WebRTC fragments.
  late final NativeHevcAssembler _assembler;

  /// Elapsed time in the current statistics interval.
  final _sampleClock = Stopwatch()..start();

  /// Time since the previous recovery request.
  final _keyframeClock = Stopwatch();

  /// Frames awaiting decoding.
  late final NativeHevcFrameBuffer _pending;

  /// Optional timing trace for this session.
  _NativeHevcBenchmark? _benchmark;

  /// Stops per-frame timing once the requested observation period ends.
  void stopBenchmark() => _benchmark = null;

  /// Scheduled recovery request.
  late final Timer _keyframeTimer;

  /// Decoder calls still awaiting a platform reply.
  final _decodeTasks = <Future<void>>{};

  /// Pending connection to the host.
  Future<void>? _openingTcp;

  /// Authenticated direct video connection.
  DirectHevcTcpConnection? _tcp;

  /// Subscription to complete TCP frames.
  StreamSubscription<NativeHevcFrame>? _tcpFrames;

  /// Sequence last submitted to the decoder.
  int? _lastSubmitted;

  /// Whether shutdown has started.
  bool _closed = false;

  /// Whether the receiver accepts WebRTC fragments.
  late bool _usingDataChannel;

  /// Whether a picture has been presented.
  bool _hasPicture = false;

  /// Ready textures in the current sample.
  int _displayedFrames = 0;

  /// Highest sequence received across both video transports.
  int _previousSequence = 0;

  /// Missing or discarded access units in this interval.
  int _droppedFrames = 0;

  /// Compressed bytes received in the current sample.
  int _receivedBytes = 0;

  /// Decoder time in microseconds for this sample.
  int _decodeUs = 0;

  /// Attempts a direct connection when a host address is available.
  void connectDirectTcp(int port, Uint8List key) {
    final address = directTcpAddress;
    if (address == null || _closed || _usingDataChannel) return;
    _openingTcp ??= _connectDirectTcp(address, port, key).catchError((Object error, StackTrace stack) {
      if (!_closed && !_usingDataChannel) onDirectTcpFailure();
    });
  }

  /// Resets frame continuity for WebRTC fallback.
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

  /// Authenticates and subscribes to the direct frame stream.
  Future<void> _connectDirectTcp(InternetAddress address, int port, Uint8List key) async {
    final connection = await DirectHevcTcpConnection.connect(address, port, key);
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

  /// Accounts for incoming video and queues the frame for decoding.
  void _receiveFrame(NativeHevcFrame frame) {
    if (_closed) return;
    delivery.receive(frame.timestampUs);
    _receivedBytes += frame.data.length;
    final missing = _previousSequence == 0 ? 0 : math.max(0, frame.sequence - _previousSequence - 1);
    _previousSequence = math.max(_previousSequence, frame.sequence);
    _droppedFrames += missing;
    _benchmark?.receive(frame, _usingDataChannel, missing);
    final queued = _benchmark == null ? null : _pending.pendingSequences.toList();
    final discarded = _pending.add(frame);
    _droppedFrames += discarded;
    if (discarded > 0) _benchmark?.overflow(frame.sequence, queued!);
    if (_pending.needsKeyFrame) {
      _droppedFrames++;
      final reason = discarded > 0 ? 'queueOverflow' : 'waitingForKeyFrame';
      _benchmark?.finish(frame.sequence, false, reason);
      requestKeyFrame(reason, frame.sequence);
    }
    if (_pending.isNotEmpty) _scheduleDecode();
  }

  /// Linux can queue one successor on its serial FFmpeg worker while GTK
  /// paints the current frame. Other decoders require one call at a time.
  void _scheduleDecode() {
    final limit = defaultTargetPlatform == TargetPlatform.linux && profile.fps > 60 && _hasPicture ? 2 : 1;
    while (!_closed && _pending.isNotEmpty && _decodeTasks.length < limit) {
      late final Future<void> task;
      task = _drain().whenComplete(() {
        _decodeTasks.remove(task);
        if (!_closed && _pending.isNotEmpty) _scheduleDecode();
      });
      _decodeTasks.add(task);
    }
  }

  /// Requests a reference frame to recover from missing video.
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

  /// Submits decodable frames and handles gaps in sequence.
  Future<void> _drain() async {
    while (!_closed && _pending.isNotEmpty) {
      final frame = _pending.removeFirst();
      final previous = _lastSubmitted;
      if (!frame.keyFrame && (previous == null || frame.sequence != previous + 1)) {
        _droppedFrames++;
        final reason = previous == null ? 'noReference' : 'sequenceGap';
        _benchmark?.finish(frame.sequence, false, reason);
        requestKeyFrame(reason, frame.sequence);
        continue;
      }
      try {
        _benchmark?.startDecode(frame.sequence);
        final decode = Stopwatch()..start();
        _lastSubmitted = frame.sequence;
        final presented = await _controls.pushNativeHevcFrame(
          textureId: textureId,
          data: frame.data,
          timestampUs: frame.timestampUs,
          keyFrame: frame.keyFrame,
          traceSequence: _benchmark == null ? null : frame.sequence,
        );
        _benchmark?.finish(frame.sequence, presented, presented ? null : 'buffered');
        if (_closed) return;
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
        if (!NativeHevcDecoder.canRecover(error.code)) {
          _benchmark?.interrupt('decoderError', _pending);
          _pending.waitForKeyFrame();
          onError(error, stack);
          return;
        }
        _droppedFrames++;
        if (_lastSubmitted == frame.sequence) _lastSubmitted = null;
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

  /// Collects transport and native texture timings when tracing is enabled.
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

  /// Reports video throughput and resets the current sample.
  StreamDiagnostics readStats(List<StatsReport> reports, HostStreamDiagnostics? host) {
    final elapsed = math.max(1, _sampleClock.elapsedMicroseconds);
    final candidate = _MediaStats.selectedCandidatePair(reports, null);
    final sample = (
      width: profile.width,
      height: profile.height,
      fps: _displayedFrames * 1000000 / elapsed,
      bitrateMbps: _receivedBytes * 8 / elapsed,
      jitterMs: null,
      jitterBufferMs: null,
      averageDecodeMs: _displayedFrames == 0 ? null : _decodeUs / _displayedFrames / 1000,
      decoderImplementation: _controls.decoder,
      droppedFrames: _droppedFrames,
      keyFramesDecoded: null,
      freezeCount: null,
      codec: 'HEVC Native',
      packetLossPercent: null,
      frameDeliveryMs: delivery.takeMeanMs(),
      receiverProcessingMs: null,
      roundTripMs: _MediaStats.roundTripMs(candidate),
      candidateProtocol: _tcp != null ? 'tcp-direct' : _MediaStats.candidateProtocol(reports, candidate),
      stalled: false,
      host: host,
    );
    _sampleClock.reset();
    _displayedFrames = 0;
    _droppedFrames = 0;
    _receivedBytes = 0;
    _decodeUs = 0;
    return sample;
  }

  /// Stops receiving frames and releases the decoder.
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
      await Future.wait(_decodeTasks);
    } finally {
      await flushTrace?.call();
      await _controls.closeNativeHevcDecoder(textureId);
    }
  }
}

/// Metadata only. Each platform uses the same monotonic clock as its decoder.
/// A submission can complete in a later batch than its assembled frame.
final class _NativeHevcBenchmark {
  /// Native clock shared with decoder events, in microseconds.
  static final _clock = (Platform.isLinux ? ffi.DynamicLibrary.process() : ffi.DynamicLibrary.executable())
      .lookupFunction<ffi.Int64 Function(), int Function()>(Platform.isLinux ? 'g_get_monotonic_time' : 'PunkTraceNowUs', isLeaf: true);

  /// Maximum entries retained per trace buffer.
  static const _capacity = 2048;

  /// Session start time in microseconds.
  final sessionUs = _clock();

  /// Arrival records for complete access units.
  var _received = <Map<String, Object>>[];

  /// Presentation timings returned by the native decoder.
  var _textures = <Map<String, int>>[];

  /// Decoder outcomes by sequence.
  var _outcomes = <Map<String, Object?>>[];

  /// Transport and recovery events.
  var _events = <Map<String, Object>>[];

  /// Missing frame count in this interval.
  var _missingSequences = 0;

  /// Queued frames discarded before decoding.
  var _replacedPending = 0;

  /// Trace entries dropped due to capacity limits.
  var _lost = 0;

  /// Submission timestamps for outstanding native calls, keyed by frame.
  final _decodingUs = <int, int>{};

  /// Incomplete frame being traced.
  ({int sequence, int size, bool keyFrame, int firstUs})? _partial;

  /// Reads the shared clock in microseconds.
  int now() => _clock();

  /// Records a timestamped session event.
  void event(String type, String reason, [int? sequence]) {
    if (_events.length >= _capacity) {
      _lost++;
      return;
    }
    _events.add({'type': type, 'reason': reason, 'atUs': now(), 'sequence': ?sequence});
  }

  /// Tracks arrival of the first fragment of an access unit.
  void fragment(int sequence, int size, bool keyFrame, [int? firstUs]) {
    final at = firstUs ?? now();
    _discardPartial('superseded');
    _partial = (sequence: sequence, size: size, keyFrame: keyFrame, firstUs: at);
  }

  /// Records the loss of an incomplete access unit.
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

  /// Marks a break in frame delivery.
  void interrupt(String reason, NativeHevcFrameBuffer queue) {
    event('interrupt', reason);
    _discardPartial(reason);
    for (final sequence in queue.pendingSequences) {
      finish(sequence, false, reason);
    }
  }

  /// Accounts for frames evicted from the decode queue.
  void overflow(int sequence, List<int> discarded) {
    event('queueOverflow', 'pending', sequence);
    _replacedPending += discarded.length;
    for (final dropped in discarded) {
      finish(dropped, false, 'queueOverflow');
    }
  }

  /// Records frame arrival and sequence gaps.
  void receive(NativeHevcFrame frame, bool usingDataChannel, int missing) {
    final at = now();
    final first = _partial?.firstUs;
    _partial = null;
    _missingSequences += missing;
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

  /// Marks the start of decoder work for a sequence.
  void startDecode(int sequence) {
    _decodingUs[sequence] = now();
  }

  /// Records the decoder result and elapsed time.
  void finish(int sequence, bool presented, String? reason) {
    final at = now();
    final started = _decodingUs.remove(sequence);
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

  /// Combines native and Dart timing records and starts a new sample.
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
          reads.add({'readUs': batch[i++], 'textureId': batch[i++], 'sequence': batch[i++], 'unique': batch[i++] == 1});
          if (reads.last['unique'] == true) unique++;
        }
      }
    }
    final sample = <String, Object>{
      'sessionUs': sessionUs,
      'sampleUs': now(),
      'clock': Platform.isLinux ? 'monotonic-us' : 'QPC-us',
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
