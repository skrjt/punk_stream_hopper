part of 'desktop_media.dart';

/// Сеанс просмотра удалённого экрана с отправкой ввода
final class MediaClientSession {
  MediaClientSession._(
    this._renderer,
    this._input, {
    required RTCPeerConnection peer,
    required this.offer,
    required void Function() onClosed,
  }) {
    _connection = _MediaPeer(
      peer,
      onClosed: onClosed,
      release: _disposeRenderer,
    );
    _connection.watchInput(_input);
    _renderer.onResize = _updateAspectRatio;
    // В Windows медиапоток доступен рендереру после регистрации в onAddStream
    peer.onAddStream = _onAddStream;
  }

  late final _MediaPeer _connection;
  final RTCVideoRenderer _renderer;
  final RTCDataChannel _input;
  final _aspectRatio = ValueNotifier<double?>(null);
  Future<void>? _videoBinding;

  /// Предложение WebRTC с локальными ICE-кандидатами для канала согласования
  final String offer;

  /// Отношение ширины к высоте кадра с учётом поворота
  ///
  /// Может быть null до получения первого размера кадра
  double? get aspectRatio => _aspectRatio.value;

  /// Изменения пропорций декодированного изображения во время сеанса
  ValueListenable<double?> get aspectRatioChanges => _aspectRatio;

  /// Устанавливает ответ хоста для запуска обмена медиа и вводом
  Future<void> complete(String answer) {
    if (!_connection.isOpen) {
      return Future.error(StateError('Сеанс просмотра уже закрыт'));
    }
    return _connection.peer.setRemoteDescription(
      RTCSessionDescription(answer, 'answer'),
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
      if (!_connection.isOpen ||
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
    } finally {
      _aspectRatio.removeListener(update);
      await subscription.cancel();
    }
  }

  /// Отправляет событие в надёжный упорядоченный канал после его открытия
  void sendInput(String payload) {
    if (!_connection.isOpen ||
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

  /// Поверхность удалённого изображения с сохранением пропорций
  Widget buildSurface() => ValueListenableBuilder<RTCVideoValue>(
    valueListenable: _renderer,
    builder: (context, frame, child) {
      if (frame.width <= 0 || frame.height <= 0 || !_renderer.renderVideo) {
        return const SizedBox.expand();
      }
      return RTCVideoView(_renderer);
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
    _renderer.onResize = null;
    _aspectRatio.dispose();
    await _videoBinding;
    await _renderer.dispose();
  }
}
