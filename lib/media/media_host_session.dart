part of 'desktop_media.dart';

/// Сеанс захвата экрана с одним авторизованным клиентом
final class MediaHostSession {
  MediaHostSession._({
    required RTCPeerConnection peer,
    required MediaStream capture,
    required this.answer,
    required void Function(String) onInput,
    required void Function() onClosed,
    Future<StreamProfile> Function(StreamProfile)? tune,
  }) : _connection = _MediaPeer(
         peer,
         onClosed: onClosed,
         release: capture.dispose,
       ) {
    peer.onDataChannel = (channel) {
      if (channel.label != _inputLabel || _input != null) return;
      _input = channel;
      _connection.watchInput(channel);
      channel.onMessage = (message) {
        if (_connection.isOpen && !message.isBinary) {
          final payload = message.text;
          if (payload.startsWith('["stream-profile"')) {
            if (_decodeControl(payload)
                case [
                  _tuneProfile,
                  final int id,
                  final int width,
                  final int height,
                  final int fps,
                ]
                when id >= 0 &&
                    (width >= 2 && width <= 3840) &&
                    (height >= 2 && height <= 2160) &&
                    (fps >= 1 && fps <= 60)) {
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

  final _MediaPeer _connection;
  RTCDataChannel? _input;
  bool _isTuning = false;

  /// Ответ WebRTC с локальными ICE-кандидатами для канала согласования
  final String answer;

  /// Останавливает захват и освобождает соединение
  Future<void> close() => _connection.close();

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
