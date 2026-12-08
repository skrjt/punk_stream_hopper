part of 'desktop_media.dart';

/// Сеанс просмотра удалённого экрана с отправкой ввода
final class MediaClientSession {
  MediaClientSession._(
    this._renderer,
    this._input, {
    required RTCPeerConnection peer,
    required this.offer,
    required this._tcpOnly,
    required this._lanAddresses,
    required void Function() onClosed,
  }) {
    _connection = _MediaPeer(
      peer,
      onClosed: onClosed,
      release: _disposeRenderer,
    );
    _connection.watchInput(_input);
    if (_lanAddresses != null) {
      peer.onSelectedCandidatePairChanged = (pair) {
        _lanPairConfirmed = false;
        _checkLanPair(
          _parseIceCandidate(pair.local.candidate ?? '')?.address,
          _parseIceCandidate(pair.remote.candidate ?? '')?.address,
        );
      };
    }
    _input.onMessage = (message) {
      if (message.isBinary || !_connection.isOpen) return;
      if (message.text.startsWith('["$_hostStatsReply"')) {
        _acceptHostStats(message.text);
        return;
      }
      if (_profileUpdate == null) return;
      final reply = _decodeControl(message.text);
      if (reply is! List ||
          reply.length < 2 ||
          reply[0] != _tuneAck ||
          reply[1] != _profileSequence ||
          _profileUpdate!.isCompleted) {
        return;
      }
      _profileUpdate!.complete(switch (reply) {
        [_, _, final int width, final int height, final int fps] => (
          width: width,
          height: height,
          fps: fps,
        ),
        _ => null,
      });
    };
    _renderer.onResize = _updateAspectRatio;
    // В Windows медиапоток доступен рендереру после регистрации в onAddStream
    peer.onAddStream = _onAddStream;
  }

  late final _MediaPeer _connection;
  final RTCVideoRenderer _renderer;
  final RTCDataChannel _input;
  final bool _tcpOnly;
  final ({String local, String remote})? _lanAddresses;
  bool _lanPairConfirmed = false;
  FormatException? _lanPairFailure;
  final _aspectRatio = ValueNotifier<double?>(null);
  final _diagnostics = ValueNotifier<StreamDiagnostics?>(null);
  final _measurements = _MediaDiagnostics();
  static const _hostStatsTimeout = Duration(seconds: 3);
  Timer? _statsTimer;
  bool _readingStats = false;
  HostStreamDiagnostics? _hostStats;
  Stopwatch? _hostStatsRequestAge;
  int _hostStatsSequence = 0;
  bool _receivedHostStats = false;
  int _profileSequence = 0;
  Completer<StreamProfile?>? _profileUpdate;
  Future<void>? _videoBinding;

  /// Предложение WebRTC с локальными ICE-кандидатами для канала согласования
  final String offer;

  /// Отношение ширины к высоте кадра с учётом поворота
  ///
  /// Может быть null до получения первого размера кадра
  double? get aspectRatio => _aspectRatio.value;

  /// Изменения пропорций декодированного изображения во время сеанса
  ValueListenable<double?> get aspectRatioChanges => _aspectRatio;
  ValueListenable<StreamDiagnostics?> get streamDiagnostics => _diagnostics;

  /// Устанавливает ответ хоста для запуска обмена медиа и вводом
  Future<void> complete(String answer) async {
    if (!_connection.isOpen) {
      throw StateError('Сеанс просмотра уже закрыт');
    }
    final lanAddress = _lanAddresses?.remote;
    final sdp = _tcpOnly || lanAddress != null
        ? _restrictIceCandidates(
            answer,
            tcpOnly: _tcpOnly,
            lanAddress: lanAddress,
            noCandidates: lanAddress != null
                ? 'Хост не предложил ICE-кандидаты для LAN-адреса $lanAddress.'
                : 'Хост не предложил ICE-кандидаты TCP.',
          )
        : answer;
    return _connection.peer.setRemoteDescription(
      RTCSessionDescription(sdp, 'answer'),
    );
  }

  /// Освобождает соединение и поверхность просмотра
  Future<void> close() => _connection.close();

  /// Ожидает первый размер кадра и готовность канала ввода
  Future<void> waitUntilReady({
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final ready = Completer<void>();
    void update() {
      if (ready.isCompleted) return;
      if (_lanPairFailure case final failure?) {
        ready.completeError(failure);
      } else if (!_connection.isOpen ||
          _input.state == RTCDataChannelState.RTCDataChannelClosed) {
        ready.completeError(
          StateError('Соединение закрыто до получения первого кадра'),
        );
      } else if (_aspectRatio.value != null &&
          _input.state == RTCDataChannelState.RTCDataChannelOpen) {
        ready.complete();
      }
    }

    final subscription = _input.stateChangeStream.listen(
      (_) => update(),
      onDone: update,
    );
    _aspectRatio.addListener(update);
    update();
    try {
      await ready.future.timeout(timeout);
      if (_lanAddresses != null) await _confirmLanPair();
      _statsTimer ??= Timer.periodic(
        const Duration(milliseconds: 1500),
        (_) => unawaited(_pollStats()),
      );
      unawaited(_pollStats());
    } finally {
      _aspectRatio.removeListener(update);
      await subscription.cancel();
    }
  }

  Future<StreamProfile> updateStreamProfile(StreamProfile profile) async {
    if (!_connection.isOpen ||
        _input.state != RTCDataChannelState.RTCDataChannelOpen) {
      throw StateError('Сеанс уже завершён');
    }
    if (_profileUpdate != null) {
      throw StateError('Настройки ещё применяются');
    }
    final update = Completer<StreamProfile?>();
    _profileUpdate = update;
    final id = ++_profileSequence;
    try {
      await _input.send(
        RTCDataChannelMessage(
          jsonEncode([
            _tuneProfile,
            id,
            profile.width,
            profile.height,
            profile.fps,
          ]),
        ),
      );
      final applied = await update.future.timeout(
        const Duration(seconds: 4),
        onTimeout: () => throw StateError(
          'Хост не подтвердил смену качества. Задайте настройки при новом подключении.',
        ),
      );
      if (applied == null) throw StateError('Хост отклонил параметры качества');
      return applied;
    } finally {
      _profileUpdate = null;
    }
  }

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
        _diagnostics.value = _measurements.read(
          reports,
          _renderer.value,
          _hostStats,
        );
      }
    } catch (_) {
      // Некоторые сборки WebRTC не предоставляют статистику для всех дорожек.
      if (_connection.isOpen) {
        if (_lanAddresses != null && !_lanPairConfirmed) {
          _connection.connectionLost();
          return;
        }
        _diagnostics.value = _measurements.read(
          const [],
          _renderer.value,
          _hostStats,
        );
      }
    } finally {
      _readingStats = false;
    }
  }

  Future<void> _confirmLanPair() async {
    if (!_lanPairConfirmed && _lanPairFailure == null) {
      try {
        final reports = await _connection.peer.getStats().timeout(
          const Duration(seconds: 2),
        );
        _checkReportedLanPair(reports);
      } catch (_) {
        // Без отчёта используем только подтверждение от события ICE.
      }
    }
    if (_lanPairFailure case final failure?) throw failure;
    if (!_lanPairConfirmed || !_connection.isOpen) {
      throw const FormatException(
        'Не удалось подтвердить соединение между выбранными LAN-адресами.',
      );
    }
  }

  void _checkReportedLanPair(List<StatsReport> reports) {
    final candidate = _selectedCandidatePair(reports, null);
    if (candidate == null) return;
    String? address(StatsReport? report) {
      final value = report?.values['address'] ?? report?.values['ip'];
      return value is String && value.isNotEmpty ? value : null;
    }

    _checkLanPair(
      address(_pairCandidate(reports, candidate, local: true)),
      address(_pairCandidate(reports, candidate, local: false)),
    );
  }

  void _checkLanPair(String? local, String? remote) {
    final expected = _lanAddresses!;
    if ((local != null && local != expected.local) ||
        (remote != null && remote != expected.remote)) {
      _lanPairFailure = const FormatException(
        'WebRTC выбрал другой маршрут вместо указанных LAN-адресов.',
      );
      _connection.connectionLost();
    } else if (local == expected.local && remote == expected.remote) {
      _lanPairConfirmed = true;
    }
  }

  void _requestHostStats() {
    final pending = _hostStatsRequestAge;
    if (pending != null && pending.elapsed < _hostStatsTimeout) return;
    if (pending != null) _hostStats = null;
    _hostStatsRequestAge = null;
    // У старых хостов нет ответа на эту команду.
    if ((!_receivedHostStats && _hostStatsSequence >= 3) ||
        _input.state != RTCDataChannelState.RTCDataChannelOpen ||
        (_input.bufferedAmount ?? 0) >= 4096) {
      return;
    }
    final request = jsonEncode([_hostStatsRequest, ++_hostStatsSequence]);
    _hostStatsRequestAge = Stopwatch()..start();
    unawaited(
      _input.send(RTCDataChannelMessage(request)).catchError((Object _) {}),
    );
  }

  void _acceptHostStats(String payload) {
    final pending = _hostStatsRequestAge;
    if (pending == null || pending.elapsed >= _hostStatsTimeout) return;
    if (_decodeControl(payload, maxLength: _hostStatsReplyLimit)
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
        ]
        when id == _hostStatsSequence) {
      _hostStatsRequestAge = null;
      _receivedHostStats = true;
      _hostStats = (
        captureFps: _stat(captureFps),
        encodedFps: _stat(encodedFps),
        averageEncodeMs: _stat(averageEncodeMs),
        availableOutgoingMbps: _stat(outgoingMbps),
        qualityLimitationReason: _qualityLimitation(qualityLimitation),
        encoderImplementation: _encoderName(encoder),
        powerEfficientEncoder: _statsBool(powerEfficient),
      );
    }
  }

  /// Отправляет событие в надёжный упорядоченный канал после его открытия
  void sendInput(String payload) {
    if (!_connection.isOpen ||
        (_lanAddresses != null && !_lanPairConfirmed) ||
        _input.state != RTCDataChannelState.RTCDataChannelOpen) {
      return;
    }
    unawaited(
      _input.send(RTCDataChannelMessage(payload)).catchError((
        Object error,
        StackTrace stack,
      ) {
        if (_connection.isOpen) {
          _reportMediaError(error, stack, 'Передача события ввода');
          _connection.connectionLost();
        }
      }),
    );
  }

  /// Текстура удалённого изображения, занимающая заданную область ввода
  Widget buildSurface() => ValueListenableBuilder<RTCVideoValue>(
    valueListenable: _renderer,
    builder: (context, frame, child) {
      final textureId = _renderer.textureId;
      if (frame.width <= 0 ||
          frame.height <= 0 ||
          !_renderer.renderVideo ||
          textureId == null) {
        return const SizedBox.expand();
      }
      return Texture(textureId: textureId);
    },
  );

  void _updateAspectRatio() {
    final frame = _renderer.value;
    if (frame.width > 0 && frame.height > 0 && _connection.isOpen) {
      _aspectRatio.value = frame.aspectRatio;
    }
  }

  void _onAddStream(MediaStream stream) {
    final tracks = stream.getVideoTracks();
    if (tracks.isEmpty || _videoBinding != null) {
      return;
    }
    _videoBinding = _attachVideo(stream, tracks.first.id);
  }

  Future<void> _attachVideo(MediaStream stream, String? trackId) async {
    try {
      await _renderer.setSrcObject(stream: stream, trackId: trackId);
    } catch (error, stack) {
      if (_connection.isOpen) {
        _reportMediaError(error, stack, 'Привязка удалённой видеодорожки');
        _connection.connectionLost();
      }
    }
  }

  Future<void> _disposeRenderer() async {
    _statsTimer?.cancel();
    _input.onMessage = null;
    _renderer.onResize = null;
    _aspectRatio.dispose();
    _diagnostics.dispose();
    await _videoBinding;
    await _renderer.dispose();
  }
}
