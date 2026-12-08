part of 'desktop_media.dart';

/// Сеанс захвата экрана с одним авторизованным клиентом
final class MediaHostSession {
  MediaHostSession._({
    required RTCPeerConnection peer,
    required MediaStream capture,
    required this.answer,
    required void Function(String) onInput,
    required void Function() onClosed,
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
          onInput(message.text);
        }
      };
    };
  }

  final _MediaPeer _connection;
  RTCDataChannel? _input;

  /// Ответ WebRTC с локальными ICE-кандидатами для канала согласования
  final String answer;

  /// Останавливает захват и освобождает соединение
  Future<void> close() => _connection.close();
}
