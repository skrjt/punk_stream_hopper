import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Bounds a complete HTTP message even when chunks arrive very slowly.
final class LanMessage {
  const LanMessage({required this.maxBytes, required this.timeout, required this.timeoutMessage, required this.tooLarge});

  /// Maximum body size before decoding.
  final int maxBytes;

  /// Deadline shared by all chunks.
  final Duration timeout;

  /// Context for timeouts between reads.
  final String timeoutMessage;

  /// Protocol-specific rejection for oversized bodies.
  final Exception tooLarge;

  /// Closes an excess connection without buffering a response.
  static Future<void> abort(HttpResponse response) async {
    try {
      final socket = await response.detachSocket(writeHeaders: false);
      socket.destroy();
    } on Object catch (error) {
      // Cancelling the body subscription may have closed the socket.
      if (error is! IOException && error is! StateError) rethrow;
    }
  }

  /// Decodes a complete JSON body within the same byte and time limits.
  Future<Object?> readJson(Stream<List<int>> stream) async => jsonDecode(utf8.decode(await _read(stream)));

  /// Cancels the subscription on completion, rejection or timeout.
  Future<List<int>> _read(Stream<List<int>> stream) async {
    final clock = Stopwatch()..start();
    final chunks = StreamIterator(stream);
    final body = <int>[];
    try {
      while (true) {
        final remaining = timeout - clock.elapsed;
        if (remaining <= Duration.zero) throw TimeoutException(timeoutMessage);
        if (!await chunks.moveNext().timeout(remaining)) return body;
        final chunk = chunks.current;
        if (body.length + chunk.length > maxBytes) throw tooLarge;
        body.addAll(chunk);
      }
    } finally {
      await chunks.cancel();
    }
  }
}
