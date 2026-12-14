part of 'desktop_media.dart';

/// Screen capture shared with a single authorized viewer.
final class MediaHostSession {
  MediaHostSession._({
    required RTCPeerConnection peer,
    required Future<void> Function() release,
    required this.answer,
    required this._onInput,
    required void Function() onClosed,
    required this._screen,
    this._nativeHevc,
    this._tune,
  }) : _releaseCapture = release {
    _connection = _MediaPeer(peer, onClosed: onClosed, release: _release);
    peer.onDataChannel = _bindChannel;
  }

  /// Receives input payloads after session commands have been handled.
  final void Function(String) _onInput;

  /// Capture geometry available for viewer queries.
  final ScreenCaptureSource? _screen;

  /// Optional encoder adjustment returning the applied profile.
  final Future<StreamProfile> Function(StreamProfile)? _tune;

  /// Peer lifetime shared by control and media channels.
  late final _MediaPeer _connection;

  /// Releases the active capture source.
  final Future<void> Function() _releaseCapture;

  /// Text exchange for a supporting viewer.
  ClipboardSync? _clipboard;

  /// Native capture sender when HEVC was negotiated.
  final _NativeHevcSender? _nativeHevc;

  /// History for computing outbound rates.
  final _measurements = _HostMediaDiagnostics();

  /// Elapsed time since the last accepted statistics query.
  final _statsRateLimit = Stopwatch();

  /// First accepted control and input channel.
  RTCDataChannel? _input;

  /// Whether a quality change is still pending.
  bool _isTuning = false;

  /// Whether a statistics query is already in progress.
  bool _readingStats = false;

  /// Whether geometry was already announced to this viewer.
  bool _sentGeometry = false;

  /// WebRTC answer including local ICE candidates.
  final String answer;

  /// Stops capture and releases the connection.
  Future<void> close() => _connection.close();

  /// Attaches only supported channels to the active peer.
  void _bindChannel(RTCDataChannel channel) {
    if (channel.label == ClipboardSync.label) {
      _clipboard ??= _connection.bindClipboard(channel);
      return;
    }
    final native = _nativeHevc;
    if (channel.label == _nativeHevcLabel && native != null) {
      native.bind(channel, _connection.connectionLost);
      return;
    }
    if (channel.label != _inputLabel || _input != null) return;
    _input = channel;
    _connection.watchInput(channel);
    channel.onMessage = (message) {
      if (_connection.isOpen && !message.isBinary) _receive(channel, message.text);
    };
  }

  /// Routes control commands separately from input payloads.
  void _receive(RTCDataChannel channel, String payload) {
    if (payload.startsWith('["$_hostStatsRequest"')) {
      if (_MediaPeer.decodeControl(payload) case [_hostStatsRequest, final int id, ...final options]
          when id > 0 && (options.isEmpty || (options.length == 1 && options.first == 'frame-clock'))) {
        unawaited(_sendStats(channel, id, includeClock: options.isNotEmpty));
      }
      return;
    }
    if (payload == '["$_desktopGeometry"]') {
      if (_screen != null && !_sentGeometry) {
        _sentGeometry = true;
        unawaited(_sendGeometry(channel, _screen));
      }
      return;
    }
    if (payload.startsWith('["$_tuneProfile"')) {
      _receiveProfile(channel, payload);
      return;
    }
    final native = _nativeHevc;
    switch (payload) {
      case _directHevcTcpRequest when native != null:
        native.openDirectTcp(channel);
      case _directHevcTcpFallback when native != null:
        native.useDataChannel();
      case _nativeHevcKeyframeRequest when native != null:
        native.requestKeyFrame();
      default:
        _onInput(payload);
    }
  }

  /// Accepts only well-formed requests within encoding limits.
  void _receiveProfile(RTCDataChannel channel, String payload) {
    if (_MediaPeer.decodeControl(payload) case [_tuneProfile, final int id, final int width, final int height, final int fps]
        when id >= 0) {
      final profile = (width: width, height: height, fps: fps);
      if (StreamGeometry.isValidProfile(profile)) unawaited(_applyTuning(channel, id, profile));
    }
  }

  /// Stops clipboard exchange and releases capture resources.
  Future<void> _release() {
    _clipboard?.close();
    return _releaseCapture();
  }

  /// Reports physical desktop dimensions independently of video quality.
  Future<void> _sendGeometry(RTCDataChannel channel, ScreenCaptureSource screen) async {
    try {
      await channel.send(RTCDataChannelMessage(jsonEncode([_desktopGeometry, screen.width, screen.height])));
    } catch (_) {
      // Geometry reporting is optional for video and input.
    }
  }

  /// Returns a rate-limited sample of capture and encoding statistics.
  Future<void> _sendStats(RTCDataChannel channel, int id, {required bool includeClock}) async {
    if (_readingStats || (_statsRateLimit.isRunning && _statsRateLimit.elapsed < const Duration(seconds: 1))) {
      return;
    }
    _readingStats = true;
    _statsRateLimit
      ..reset()
      ..start();
    try {
      final reports = await _connection.peer.getStats();
      if (!_connection.isOpen || channel.state != RTCDataChannelState.RTCDataChannelOpen) {
        return;
      }
      final host = _measurements.read(reports);
      final native = _nativeHevc;
      final processingUs = _statsRateLimit.elapsedMicroseconds;
      final hostUs = includeClock ? await native?.readClockUs() : null;
      if (!_connection.isOpen || channel.state != RTCDataChannelState.RTCDataChannelOpen) return;
      final payload = jsonEncode([
        _hostStatsReply,
        id,
        host.captureFps,
        native?.readEncodedFps() ?? host.encodedFps,
        host.averageEncodeMs,
        host.availableOutgoingMbps,
        host.qualityLimitationReason,
        native?.encoder ?? host.encoderImplementation,
        native == null ? host.powerEfficientEncoder : (Platform.isMacOS ? true : null),
        if (hostUs != null) ...[hostUs, processingUs],
      ]);
      if (payload.length <= _hostStatsReplyLimit) {
        await channel.send(RTCDataChannelMessage(payload));
      }
    } catch (_) {
      // A statistics failure must leave video and control available.
    } finally {
      _readingStats = false;
    }
  }

  /// Acknowledges the applied quality or reports rejection.
  Future<void> _applyTuning(RTCDataChannel channel, int id, StreamProfile profile) async {
    if (_isTuning) return;
    _isTuning = true;
    final List<Object> reply = [_tuneAck, id];
    try {
      final applied = profile.fps <= 60 ? await _tune?.call(profile) : null;
      if (applied != null) {
        reply.addAll([applied.width, applied.height, applied.fps]);
      }
    } catch (error, stack) {
      if (_connection.isOpen) {
        _MediaPeer.reportError(error, stack, 'Setting screen quality');
      }
    } finally {
      _isTuning = false;
    }
    if (!_connection.isOpen) return;
    try {
      await channel.send(RTCDataChannelMessage(jsonEncode(reply)));
    } catch (error, stack) {
      if (_connection.isOpen) {
        _MediaPeer.reportError(error, stack, 'Replying to a quality request');
      }
    }
  }
}
