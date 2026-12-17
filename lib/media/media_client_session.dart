part of 'desktop_media.dart';

/// Remote screen viewer with a reliable input channel.
final class MediaClientSession {
  MediaClientSession._(
    this._renderer,
    this._input, {
    required RTCPeerConnection peer,
    required RTCDataChannel clipboard,
    required this.offer,
    required RTCDataChannel? nativeVideo,
    required this._directTcpAddress,
    required this._tcpOnly,
    required this._lanAddresses,
    required void Function() onClosed,
  }) : _nativeVideo = nativeVideo {
    if ((Platform.isWindows || Platform.isLinux) && nativeVideo != null && (_benchmarkPath?.isNotEmpty ?? false)) {
      _trace = _NativeHevcBenchmark();
    }
    _connection = _MediaPeer(peer, onClosed: onClosed, release: _disposeRenderer);
    _connection.watchInput(_input);
    _clipboard = _connection.bindClipboard(clipboard);
    if (nativeVideo != null) _connection.watchInput(nativeVideo);
    if (_lanAddresses != null) {
      peer.onSelectedCandidatePairChanged = (pair) {
        _lanPairConfirmed = false;
        _checkLanPair(
          _IceCandidates.parse(pair.local.candidate ?? '')?.address,
          _IceCandidates.parse(pair.remote.candidate ?? '')?.address,
        );
      };
    }
    _input.onMessage = _onMessage;
    _renderer?.onResize = _updateAspectRatio;
    // Windows requires stream registration in onAddStream before rendering.
    if (_renderer != null) peer.onAddStream = _onAddStream;
  }

  /// Maximum age of an outstanding statistics request.
  static const _hostStatsTimeout = Duration(seconds: 3);

  /// Owns connection teardown and the remote close notification.
  late final _MediaPeer _connection;

  /// Text synchronization bound to this peer.
  late final ClipboardSync _clipboard;

  /// Standard video surface when rendering a WebRTC track.
  final RTCVideoRenderer? _renderer;

  /// Reliable channel for input and session control.
  final RTCDataChannel _input;

  /// Optional encoded video channel and fallback for direct transport.
  final RTCDataChannel? _nativeVideo;

  /// Host address eligible for a direct video connection.
  final InternetAddress? _directTcpAddress;

  /// Whether a new transport ticket can be accepted.
  bool _waitingForTcpTicket = false;

  /// Native decoder and texture for this session.
  _NativeHevcReceiver? _nativeHevc;

  /// Fixed encoding selected in the authenticated HEVC answer.
  StreamProfile? get nativeProfile => _nativeHevc?.profile;

  /// Whether negotiation must exclude non-TCP candidates.
  final bool _tcpOnly;

  /// Required local and remote addresses for a LAN-only connection.
  final ({String local, String remote})? _lanAddresses;

  /// Whether the selected route matches both requested addresses.
  bool _lanPairConfirmed = false;

  /// Persistent route rejection preventing further input.
  FormatException? _lanPairFailure;

  /// Last known image proportions for coordinate mapping.
  final _aspectRatio = ValueNotifier<double?>(null);

  /// Observable snapshot of incoming video statistics.
  final _diagnostics = ValueNotifier<StreamDiagnostics?>(null);

  /// History used to calculate rates across reports.
  final _measurements = _MediaDiagnostics();

  /// Optional output destination for benchmark samples.
  String? _benchmarkPath = Platform.environment['PUNK_BENCHMARK_TRACE'];

  /// Optional limit for recording a live session.
  final _benchmarkSeconds = int.tryParse(Platform.environment['PUNK_BENCHMARK_SECONDS'] ?? '');

  /// Native cadence measurements when tracing is enabled.
  _NativeHevcBenchmark? _trace;

  /// Pending write protecting trace order.
  Future<void>? _traceWrite;

  /// Periodic measurement schedule.
  Timer? _statsTimer;

  /// Prevents overlapping statistics reads.
  bool _readingStats = false;

  /// Latest measurements reported by the host.
  HostStreamDiagnostics? _hostStats;

  /// Elapsed time since requesting remote statistics.
  Stopwatch? _hostStatsRequestAge;

  /// Older native hosts only accept the original two-field request.
  bool _requestFrameClock = true;

  /// Correlation identifier for host measurements.
  int _hostStatsSequence = 0;

  /// Whether the host has demonstrated statistics support.
  bool _receivedHostStats = false;

  /// Correlation identifier for quality changes.
  int _profileSequence = 0;

  /// Pending acknowledgement of a quality request.
  Completer<StreamProfile?>? _profileUpdate;

  /// Outstanding attachment of a remote video track.
  Future<void>? _videoBinding;

  /// Latest desktop size announced by the host.
  StreamDesktopSize? _actualDesktopSize;

  /// WebRTC offer including local ICE candidates.
  final String offer;

  /// Physical host dimensions when available.
  StreamDesktopSize? get actualDesktopSize => _actualDesktopSize;

  /// Width to height ratio after rotation.
  ///
  /// Null until the first frame dimensions are available.
  double? get aspectRatio => _aspectRatio.value;

  /// Changes to the aspect ratio of the decoded image.
  ValueListenable<double?> get aspectRatioChanges => _aspectRatio;

  /// Current measurements or null before the first sample.
  ValueListenable<StreamDiagnostics?> get streamDiagnostics => _diagnostics;

  /// Applies the host answer to start exchanging media and input.
  Future<void> complete(String answer) async {
    if (!_connection.isOpen) {
      throw StateError('Viewer session already closed');
    }
    if (_nativeVideo case final wire?) {
      if (_nativeHevc != null) {
        throw StateError('Native video already negotiated');
      }
      final profile = _HevcDescription.readAnswer(answer);
      _trace?.event('answer', 'nativeHevc');
      final decoder = NativeHevcDecoder.current!;
      final textureId = await decoder.createNativeHevcDecoder(
        width: profile.width,
        height: profile.height,
        fps: profile.fps,
        nativeSurface: defaultTargetPlatform == TargetPlatform.linux && profile.fps > 60,
      );
      if (!_connection.isOpen) {
        await decoder.closeNativeHevcDecoder(textureId);
        throw StateError('Viewer session already closed');
      }
      _nativeHevc = _NativeHevcReceiver(
        controls: decoder,
        profile: profile,
        textureId: textureId,
        wire: wire,
        directTcpAddress: _HevcDescription.directTcp.hasMatch(answer) ? _directTcpAddress : null,
        benchmark: _trace,
        sendKeyFrameRequest: () => sendInput(_nativeHevcKeyframeRequest),
        onDirectTcpFailure: _fallbackToNativeDataChannel,
        onFirstFrame: () {
          if (_connection.isOpen) {
            _aspectRatio.value = profile.width / profile.height;
          }
        },
        onError: (error, stack) {
          if (_connection.isOpen) {
            _MediaPeer.reportError(error, stack, 'Decoding native HEVC');
            _connection.connectionLost();
          }
        },
      );
      answer = _HevcDescription.strip(answer);
    }
    final lanAddress = _lanAddresses?.remote;
    final sdp = _tcpOnly || lanAddress != null
        ? _IceCandidates.restrict(
            answer,
            tcpOnly: _tcpOnly,
            lanAddress: lanAddress,
            noCandidates: lanAddress != null
                ? 'The host offered no ICE candidates for LAN address $lanAddress.'
                : 'The host offered no TCP ICE candidates.',
          )
        : answer;
    return _connection.peer.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
  }

  /// Releases the connection and rendering surface.
  Future<void> close() => _connection.close();

  /// Changes text sharing without restarting video.
  void setClipboardSyncEnabled(bool enabled) => _clipboard.setViewerEnabled(enabled);

  /// Waits for both frame dimensions and a usable input channel.
  Future<void> waitUntilReady({Duration timeout = const Duration(seconds: 12)}) async {
    final ready = Completer<void>();
    Timer? tcpRetry;
    Timer? tcpDeadline;
    var sendingTcpRequest = false;
    Future<void> requestTcpTicket() async {
      if (!_waitingForTcpTicket || sendingTcpRequest || !_connection.isOpen || _input.state != RTCDataChannelState.RTCDataChannelOpen) {
        return;
      }
      sendingTcpRequest = true;
      try {
        await _input.send(RTCDataChannelMessage(_directHevcTcpRequest));
      } catch (error, stack) {
        if (_waitingForTcpTicket && !ready.isCompleted) {
          ready.completeError(error, stack);
        }
      } finally {
        sendingTcpRequest = false;
      }
    }

    void update() {
      if (ready.isCompleted) return;
      if (_lanPairFailure case final failure?) {
        ready.completeError(failure);
      } else if (!_connection.isOpen || _input.state == RTCDataChannelState.RTCDataChannelClosed) {
        ready.completeError(StateError('Connection closed before the first frame'));
      } else if (_input.state == RTCDataChannelState.RTCDataChannelOpen) {
        if (_aspectRatio.value != null) {
          ready.complete();
        } else if (_nativeHevc?.directTcpAddress != null && tcpRetry == null) {
          _waitingForTcpTicket = true;
          tcpDeadline = Timer(const Duration(seconds: 4), _fallbackToNativeDataChannel);
          // The local channel can open before the remote listener is ready.
          tcpRetry = Timer.periodic(const Duration(milliseconds: 250), (timer) {
            if (_waitingForTcpTicket) {
              unawaited(requestTcpTicket());
            } else {
              timer.cancel();
            }
          });
          unawaited(requestTcpTicket());
        }
      }
    }

    final subscription = _input.stateChangeStream.listen((_) => update(), onDone: update);
    _aspectRatio.addListener(update);
    update();
    try {
      await ready.future.timeout(timeout);
      if (_lanAddresses != null) await _confirmLanPair();
      unawaited(_requestDesktopGeometry());
      _statsTimer ??= Timer.periodic(const Duration(milliseconds: 1500), (_) => unawaited(_pollStats()));
      unawaited(_pollStats());
    } finally {
      _waitingForTcpTicket = false;
      tcpRetry?.cancel();
      tcpDeadline?.cancel();
      _aspectRatio.removeListener(update);
      await subscription.cancel();
    }
  }

  /// Resumes encoded video on the negotiated data channel.
  void _fallbackToNativeDataChannel() {
    if (!_connection.isOpen || _input.state != RTCDataChannelState.RTCDataChannelOpen) {
      return;
    }
    _waitingForTcpTicket = false;
    _nativeHevc?.useDataChannel();
    unawaited(
      _input.send(RTCDataChannelMessage(_directHevcTcpFallback)).catchError((Object error, StackTrace stack) {
        if (_connection.isOpen) _connection.connectionLost();
      }),
    );
  }

  /// Starts direct video only for a valid pending ticket.
  void _acceptDirectTcpTicket(String payload) {
    if (!_waitingForTcpTicket) return;
    if (_MediaPeer.decodeControl(payload) case [_directHevcTcpTicket, final int port, final String encodedKey]
        when port >= 1 && port <= 65535 && encodedKey.length == 44) {
      try {
        final key = base64Url.decode(encodedKey);
        if (key.length == directHevcTcpKeyLength) {
          _waitingForTcpTicket = false;
          _nativeHevc?.connectDirectTcp(port, key);
        }
      } on FormatException {
        // Invalid tickets cannot extend the connection deadline.
      }
    }
  }

  /// Routes control replies and resolves the matching quality request.
  void _onMessage(RTCDataChannelMessage message) {
    if (message.isBinary || !_connection.isOpen) return;
    final payload = message.text;
    if (payload.startsWith('["$_directHevcTcpTicket"')) {
      _acceptDirectTcpTicket(payload);
      return;
    }
    if (payload.startsWith('["$_hostStatsReply"')) {
      _acceptHostStats(payload);
      return;
    }
    if (payload.startsWith('["$_desktopGeometry"')) {
      if (_MediaPeer.decodeControl(payload) case [_desktopGeometry, final int width, final int height]
          when width > 0 && width <= 16384 && height > 0 && height <= 16384) {
        _actualDesktopSize = (width: width, height: height);
      }
      return;
    }
    final update = _profileUpdate;
    if (update == null || update.isCompleted) return;
    final reply = _MediaPeer.decodeControl(payload);
    if (reply is! List || reply.length < 2 || reply[0] != _tuneAck || reply[1] != _profileSequence) {
      return;
    }
    update.complete(switch (reply) {
      [_, _, final int width, final int height, final int fps] => (width: width, height: height, fps: fps),
      _ => null,
    });
  }

  /// Requests physical dimensions independently of the encoded image.
  Future<void> _requestDesktopGeometry() async {
    try {
      await _input.send(RTCDataChannelMessage('["$_desktopGeometry"]'));
    } catch (_) {
      // Optional geometry must not delay startup.
    }
  }

  /// Waits for the applied profile and rejects overlapping changes.
  Future<StreamProfile> updateStreamProfile(StreamProfile profile) async {
    if (_nativeVideo != null) {
      throw FixedResolutionError();
    }
    if (!_connection.isOpen || _input.state != RTCDataChannelState.RTCDataChannelOpen) {
      throw StateError('Session already ended');
    }
    if (_profileUpdate != null) {
      throw StateError('Settings are still being applied');
    }
    final update = Completer<StreamProfile?>();
    _profileUpdate = update;
    final id = ++_profileSequence;
    try {
      await _input.send(RTCDataChannelMessage(jsonEncode([_tuneProfile, id, profile.width, profile.height, profile.fps])));
      final applied = await update.future.timeout(
        const Duration(seconds: 4),
        onTimeout: () => throw StateError('The host did not confirm the quality change. Set quality when reconnecting.'),
      );
      if (applied == null) throw StateError('The host rejected the quality settings');
      return applied;
    } finally {
      _profileUpdate = null;
    }
  }

  /// Publishes a fresh sample when no previous read is pending.
  Future<void> _pollStats() async {
    if (!_connection.isOpen) return;
    if (_lanAddresses == null || _lanPairConfirmed) _requestHostStats();
    if (_readingStats) return;
    _readingStats = true;
    try {
      final reports = await _connection.peer.getStats();
      if (_connection.isOpen && _lanAddresses != null) {
        _checkReportedLanPair(reports);
        if (!_lanPairConfirmed && _connection.isOpen) {
          _connection.connectionLost();
        }
      }
      if (_connection.isOpen) {
        final sample = _readDiagnostics(reports);
        _diagnostics.value = sample;
        if (_benchmarkPath case final path? when sample != null) {
          await (_traceWrite = _writeBenchmarkSample(path, sample, reports));
        }
      }
    } catch (_) {
      // Some WebRTC builds omit statistics for individual tracks.
      if (_connection.isOpen) {
        if (_lanAddresses != null && !_lanPairConfirmed) {
          _connection.connectionLost();
          return;
        }
        _diagnostics.value = _readDiagnostics(const []);
      }
    } finally {
      _readingStats = false;
    }
  }

  /// Combines video, route and host measurements for the active transport.
  StreamDiagnostics? _readDiagnostics(List<StatsReport> reports) {
    if (_nativeHevc case final receiver?) {
      return receiver.readStats(reports, _hostStats);
    }
    final renderer = _renderer;
    if (renderer == null) return null;
    return _measurements.read(reports, renderer.value, _hostStats);
  }

  /// Appends a bounded trace sample without delaying video delivery.
  Future<void> _writeBenchmarkSample(String path, StreamDiagnostics sample, List<StatsReport> reports) async {
    try {
      final trace = _trace;
      final seconds = _benchmarkSeconds;
      if (trace != null && seconds != null && trace.now() - trace.sessionUs >= seconds * Duration.microsecondsPerSecond) {
        _benchmarkPath = null;
        _trace = null;
        _nativeHevc?.stopBenchmark();
        return;
      }
      final host = sample.host;
      final codecId = reports.where((report) => report.type == 'inbound-rtp' && _MediaStats.isVideo(report)).firstOrNull?.values['codecId'];
      final fmtp = reports.where((report) => report.type == 'codec' && report.id == codecId).firstOrNull?.values['sdpFmtpLine'];
      final cadence = await _nativeHevc?.readBenchmarkCadence();
      final line = jsonEncode({
        'timeMs': DateTime.now().millisecondsSinceEpoch,
        'width': sample.width,
        'height': sample.height,
        'codec': sample.codec,
        'codecFmtp': fmtp is String ? fmtp : null,
        'fps': sample.fps,
        'bitrateMbps': sample.bitrateMbps,
        'decodeMs': sample.averageDecodeMs,
        'frameDeliveryMs': sample.frameDeliveryMs,
        'receiverProcessingMs': sample.receiverProcessingMs,
        'decoder': sample.decoderImplementation,
        'bufferMs': sample.jitterBufferMs,
        'roundTripMs': sample.roundTripMs,
        'lossPercent': sample.packetLossPercent,
        'freezes': sample.freezeCount,
        'droppedFrames': sample.droppedFrames,
        'captureFps': host?.captureFps,
        'encodeFps': host?.encodedFps,
        'encodeMs': host?.averageEncodeMs,
        'encoder': host?.encoderImplementation,
        'availableMbps': host?.availableOutgoingMbps,
        'limitation': host?.qualityLimitationReason,
        'protocol': sample.candidateProtocol,
        'nativeCadence': ?cadence,
      });
      await File(path).writeAsString('$line\n', mode: FileMode.append);
    } on FileSystemException {
      // Trace failures must not interrupt playback.
    }
  }

  /// Checks the active route before allowing LAN-only input.
  Future<void> _confirmLanPair() async {
    if (!_lanPairConfirmed && _lanPairFailure == null) {
      try {
        final reports = await _connection.peer.getStats().timeout(const Duration(seconds: 2));
        _checkReportedLanPair(reports);
      } catch (_) {
        // Without statistics, only an ICE event can confirm the selected route.
      }
    }
    if (_lanPairFailure case final failure?) throw failure;
    if (!_lanPairConfirmed || !_connection.isOpen) {
      throw const MediaRouteException('Could not verify the connection between the selected LAN addresses.');
    }
  }

  /// Validates the local and remote candidates reported by WebRTC.
  void _checkReportedLanPair(List<StatsReport> reports) {
    final candidate = _MediaStats.selectedCandidatePair(reports, null);
    if (candidate == null) return;
    String? address(StatsReport? report) {
      final value = report?.values['address'] ?? report?.values['ip'];
      return value is String && value.isNotEmpty ? value : null;
    }

    _checkLanPair(
      address(_MediaStats.pairCandidate(reports, candidate, local: true)),
      address(_MediaStats.pairCandidate(reports, candidate, local: false)),
    );
  }

  /// Records route confirmation or a mismatch that blocks input.
  void _checkLanPair(String? local, String? remote) {
    final expected = _lanAddresses!;
    if ((local != null && local != expected.local) || (remote != null && remote != expected.remote)) {
      _lanPairFailure = const MediaRouteException('WebRTC selected a different LAN route.');
      _connection.connectionLost();
    } else if (local == expected.local && remote == expected.remote) {
      _lanPairConfirmed = true;
    }
  }

  /// Requests a fresh sample without overlapping an existing request.
  void _requestHostStats() {
    final pending = _hostStatsRequestAge;
    if (pending != null && pending.elapsed < _hostStatsTimeout) return;
    if (pending != null) {
      _hostStats = null;
      if (!_receivedHostStats) _requestFrameClock = false;
    }
    _hostStatsRequestAge = null;
    // Older hosts do not reply to statistics requests.
    if ((!_receivedHostStats && _hostStatsSequence >= 3) ||
        _input.state != RTCDataChannelState.RTCDataChannelOpen ||
        (_input.bufferedAmount ?? 0) >= 4096) {
      return;
    }
    final request = jsonEncode([_hostStatsRequest, ++_hostStatsSequence, if (_nativeHevc != null && _requestFrameClock) 'frame-clock']);
    _hostStatsRequestAge = Stopwatch()..start();
    unawaited(_input.send(RTCDataChannelMessage(request)).catchError((Object _) {}));
  }

  /// Accepts measurements for the current request only.
  void _acceptHostStats(String payload) {
    final pending = _hostStatsRequestAge;
    if (pending == null || pending.elapsed >= _hostStatsTimeout) return;
    if (_MediaPeer.decodeControl(payload, maxLength: _hostStatsReplyLimit)
        case [
          _hostStatsReply,
          final int id,
          final captureFps,
          final encodedFps,
          final averageEncodeMs,
          final outgoingMbps,
          final qualityLimitation,
          final encoder,
          final powerEfficient,
          ...final clock,
        ]
        when id == _hostStatsSequence) {
      if (clock case [final int hostUs, final int processingUs] when _nativeHevc != null) {
        _nativeHevc!.delivery.synchronize(hostUs: hostUs, processingUs: processingUs, elapsedUs: pending.elapsedMicroseconds);
      } else if (clock.isNotEmpty) {
        return;
      }
      _hostStatsRequestAge = null;
      _receivedHostStats = true;
      _hostStats = (
        captureFps: _MediaStats.number(captureFps),
        encodedFps: _MediaStats.number(encodedFps),
        averageEncodeMs: _MediaStats.number(averageEncodeMs),
        availableOutgoingMbps: _MediaStats.number(outgoingMbps),
        qualityLimitationReason: _MediaStats.qualityLimitation(qualityLimitation),
        encoderImplementation: _MediaStats.codecImplementation(encoder),
        powerEfficientEncoder: _MediaStats.boolean(powerEfficient),
      );
    }
  }

  /// Sends input in order once the reliable channel is open.
  void sendInput(String payload) {
    if (!_connection.isOpen || (_lanAddresses != null && !_lanPairConfirmed) || _input.state != RTCDataChannelState.RTCDataChannelOpen) {
      return;
    }
    unawaited(
      _input.send(RTCDataChannelMessage(payload)).catchError((Object error, StackTrace stack) {
        if (_connection.isOpen) {
          _MediaPeer.reportError(error, stack, 'Sending an input event');
          _connection.connectionLost();
        }
      }),
    );
  }

  /// Remote texture fitted to the input area.
  Widget buildSurface() {
    if (_nativeHevc case final receiver?) {
      if (defaultTargetPlatform == TargetPlatform.linux && receiver.profile.fps > 60) {
        return LinuxHevcSurface(key: ValueKey(receiver.textureId), textureId: receiver.textureId);
      }
      return Texture(textureId: receiver.textureId);
    }
    final renderer = _renderer;
    if (renderer == null) return const SizedBox.expand();
    return ValueListenableBuilder<RTCVideoValue>(
      valueListenable: renderer,
      builder: (context, frame, child) {
        final textureId = renderer.textureId;
        if (frame.width <= 0 || frame.height <= 0 || !renderer.renderVideo || textureId == null) {
          return const SizedBox.expand();
        }
        return Texture(textureId: textureId);
      },
    );
  }

  /// Publishes changes in the displayed frame proportions.
  void _updateAspectRatio() {
    final frame = _renderer?.value;
    if (frame == null) return;
    if (frame.width > 0 && frame.height > 0 && _connection.isOpen) {
      _aspectRatio.value = frame.aspectRatio;
    }
  }

  /// Schedules attachment of the incoming stream.
  void _onAddStream(MediaStream stream) {
    final tracks = stream.getVideoTracks();
    if (tracks.isEmpty || _videoBinding != null) {
      return;
    }
    _videoBinding = _attachVideo(stream, tracks.first.id);
  }

  /// Binds video to the rendering surface while the peer is active.
  Future<void> _attachVideo(MediaStream stream, String? trackId) async {
    try {
      await _renderer?.setSrcObject(stream: stream, trackId: trackId);
    } catch (error, stack) {
      if (_connection.isOpen) {
        _MediaPeer.reportError(error, stack, 'Attaching the remote video track');
        _connection.connectionLost();
      }
    }
  }

  /// Waits for outstanding video work and releases rendering resources.
  Future<void> _disposeRenderer() async {
    _clipboard.close();
    _statsTimer?.cancel();
    _input.onMessage = null;
    _renderer?.onResize = null;
    _aspectRatio.dispose();
    _diagnostics.dispose();
    await _videoBinding;
    await _renderer?.dispose();
    final path = _benchmarkPath;
    await _nativeHevc?.close(
      flushTrace: _trace == null || path == null
          ? null
          : () async {
              await _traceWrite;
              await _writeBenchmarkSample(path, _nativeHevc!.readStats(const [], _hostStats), const []);
            },
    );
  }
}
