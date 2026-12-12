part of 'desktop_media.dart';

/// Сеанс захвата экрана с одним авторизованным клиентом
final class MediaHostSession {
  MediaHostSession._({
    required RTCPeerConnection peer,
    required Future<void> Function() release,
    required this.answer,
    required void Function(String) onInput,
    required void Function() onClosed,
    required ScreenCaptureSource? screen,
    _NativeHevcSender? nativeHevc,
    Future<StreamProfile> Function(StreamProfile)? tune,
  }) : _nativeHevc = nativeHevc,
       _releaseCapture = release {
    _connection = _MediaPeer(peer, onClosed: onClosed, release: _release);
    peer.onDataChannel = (channel) {
      if (channel.label == ClipboardSync.label) {
        _clipboard ??= _bindClipboard(channel, () => _connection.isOpen);
        return;
      }
      if (channel.label == _nativeHevcLabel && nativeHevc != null) {
        nativeHevc.bind(channel, _connection.connectionLost);
        return;
      }
      if (channel.label != _inputLabel || _input != null) return;
      _input = channel;
      _connection.watchInput(channel);
      channel.onMessage = (message) {
        if (_connection.isOpen && !message.isBinary) {
          final payload = message.text;
          if (payload.startsWith('["$_hostStatsRequest"')) {
            if (_decodeControl(payload) case [_hostStatsRequest, final int id]
                when id > 0) {
              unawaited(_sendStats(channel, id));
            }
          } else if (payload == '["$_desktopGeometry"]') {
            if (screen != null && !_sentGeometry) {
              _sentGeometry = true;
              unawaited(_sendGeometry(channel, screen));
            }
          } else if (payload == _directHevcTcpRequest && nativeHevc != null) {
            nativeHevc.openDirectTcp(channel);
          } else if (payload == _directHevcTcpFallback && nativeHevc != null) {
            nativeHevc.useDataChannel();
          } else if (payload == _nativeHevcKeyframeRequest &&
              nativeHevc != null) {
            nativeHevc.requestKeyFrame();
          } else if (payload.startsWith('["$_tuneProfile"')) {
            if (_decodeControl(payload)
                case [
                  _tuneProfile,
                  final int id,
                  final int width,
                  final int height,
                  final int fps,
                ]
                when id >= 0 &&
                    isValidStreamProfile((
                      width: width,
                      height: height,
                      fps: fps,
                    ))) {
              unawaited(
                _applyTuning(channel, id, (
                  width: width,
                  height: height,
                  fps: fps,
                ), tune),
              );
            }
          } else {
            onInput(payload);
          }
        }
      };
    };
  }

  late final _MediaPeer _connection;
  final Future<void> Function() _releaseCapture;
  ClipboardSync? _clipboard;
  final _NativeHevcSender? _nativeHevc;
  final _measurements = _HostMediaDiagnostics();
  final _statsRateLimit = Stopwatch();
  RTCDataChannel? _input;
  bool _isTuning = false;
  bool _readingStats = false;
  bool _sentGeometry = false;

  /// Ответ WebRTC с локальными ICE-кандидатами для канала согласования
  final String answer;

  /// Останавливает захват и освобождает соединение
  Future<void> close() => _connection.close();

  Future<void> _release() {
    _clipboard?.close();
    return _releaseCapture();
  }

  Future<void> _sendGeometry(
    RTCDataChannel channel,
    ScreenCaptureSource screen,
  ) async {
    try {
      await channel.send(
        RTCDataChannelMessage(
          jsonEncode([_desktopGeometry, screen.width, screen.height]),
        ),
      );
    } catch (_) {
      // Диагностика не влияет на видео и ввод.
    }
  }

  Future<void> _sendStats(RTCDataChannel channel, int id) async {
    if (_readingStats ||
        (_statsRateLimit.isRunning &&
            _statsRateLimit.elapsed < const Duration(seconds: 1))) {
      return;
    }
    _readingStats = true;
    _statsRateLimit
      ..reset()
      ..start();
    try {
      final reports = await _connection.peer.getStats();
      if (!_connection.isOpen ||
          channel.state != RTCDataChannelState.RTCDataChannelOpen) {
        return;
      }
      final host = _measurements.read(reports);
      final native = _nativeHevc;
      final payload = jsonEncode([
        _hostStatsReply,
        id,
        host.captureFps,
        native?.readEncodedFps() ?? host.encodedFps,
        host.averageEncodeMs,
        host.availableOutgoingMbps,
        host.qualityLimitationReason,
        native == null ? host.encoderImplementation : 'VideoToolbox HEVC',
        native == null ? host.powerEfficientEncoder : true,
      ]);
      if (payload.length <= _hostStatsReplyLimit) {
        await channel.send(RTCDataChannelMessage(payload));
      }
    } catch (_) {
      // При недоступной статистике видео и управление продолжают работать.
    } finally {
      _readingStats = false;
    }
  }

  Future<void> _applyTuning(
    RTCDataChannel channel,
    int id,
    StreamProfile profile,
    Future<StreamProfile> Function(StreamProfile)? tune,
  ) async {
    if (_isTuning) return;
    _isTuning = true;
    final List<Object> reply = [_tuneAck, id];
    try {
      final applied = await tune?.call(profile);
      if (applied != null) {
        reply.addAll([applied.width, applied.height, applied.fps]);
      }
    } catch (error, stack) {
      if (_connection.isOpen) {
        _reportMediaError(error, stack, 'Настройка качества экрана');
      }
    } finally {
      _isTuning = false;
    }
    if (!_connection.isOpen) return;
    try {
      await channel.send(RTCDataChannelMessage(jsonEncode(reply)));
    } catch (error, stack) {
      if (_connection.isOpen) {
        _reportMediaError(error, stack, 'Ответ на запрос качества экрана');
      }
    }
  }
}
