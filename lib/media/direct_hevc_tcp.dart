import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'native_hevc_wire.dart';

/// Length in bytes of the per-session authentication key.
const directHevcTcpKeyLength = 32;

/// Deadline for authenticating a new socket.
const _handshakeTimeout = Duration(seconds: 3);

/// Size in bytes of the fixed frame metadata.
const _headerBytes = 20;

/// One video connection. The session key is delivered over WebRTC's DTLS channel.
final class DirectHevcTcpServer {
  DirectHevcTcpServer._(this._listener, this.key) {
    _accepted.future.ignore();
    _listener.listen(_accept, onError: _accepted.completeError);
  }

  /// Listening socket owned until admission or shutdown.
  final ServerSocket _listener;

  /// Shared secret for authenticating the viewer.
  final Uint8List key;

  /// Completion of the first successful handshake.
  final _accepted = Completer<DirectHevcTcpConnection>();

  /// Candidate connection currently proving possession of the key.
  DirectHevcTcpConnection? _authenticating;

  /// Authenticated video connection.
  DirectHevcTcpConnection? _connected;

  /// Whether new connections must be rejected.
  bool _closed = false;

  /// Local TCP port advertised to the viewer.
  int get port => _listener.port;

  /// Completes with the authenticated connection or fails on shutdown.
  Future<DirectHevcTcpConnection> get accepted => _accepted.future;

  /// Listens on an ephemeral port with a fresh session key.
  static Future<DirectHevcTcpServer> bind(InternetAddress address) async {
    final random = Random.secure();
    final key = Uint8List.fromList(List.generate(directHevcTcpKeyLength, (_) => random.nextInt(256)));
    return DirectHevcTcpServer._(await ServerSocket.bind(address, 0), key);
  }

  /// Admits one candidate at a time and closes surplus sockets.
  void _accept(Socket socket) {
    if (_closed || _authenticating != null || _connected != null) {
      socket.destroy();
      return;
    }
    final connection = DirectHevcTcpConnection._(socket);
    _authenticating = connection;
    unawaited(_authenticate(connection));
  }

  /// Publishes a verified viewer and releases the listening port.
  Future<void> _authenticate(DirectHevcTcpConnection connection) async {
    try {
      await connection._authenticate(key, isClient: false).timeout(_handshakeTimeout);
      if (_closed) {
        await connection.close();
        return;
      }
      _connected = connection;
      _accepted.complete(connection);
      await _listener.close();
    } on Exception {
      await connection.close();
    } finally {
      _authenticating = null;
    }
  }

  /// Stops admission and releases owned sockets.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (!_accepted.isCompleted) {
      _accepted.completeError(StateError('TCP video channel closed'));
    }
    await Future.wait([
      _listener.close(),
      if (_authenticating case final connection?) connection.close(),
      if (_connected case final connection?) connection.close(),
    ]);
  }
}

/// Full HEVC access units on a bounded, single-viewer TCP byte stream.
final class DirectHevcTcpConnection {
  DirectHevcTcpConnection._(this._socket) : _chunks = StreamIterator(_socket) {
    _socket.setOption(SocketOption.tcpNoDelay, true);
    _socket.done.ignore();
  }

  /// Byte stream owned by this connection.
  final Socket _socket;

  /// Single subscription shared by authentication and frame reads.
  final StreamIterator<Uint8List> _chunks;

  /// Current receive buffer, possibly spanning multiple frames.
  Uint8List _chunk = Uint8List(0);

  /// First unread byte in the receive buffer.
  int _chunkOffset = 0;

  /// Shared completion of socket teardown.
  Future<void>? _closing;

  /// Incoming complete frames in wire order.
  Stream<NativeHevcFrame> get frames => readFrames();

  /// Connects to a host and verifies the session key before returning.
  static Future<DirectHevcTcpConnection> connect(InternetAddress address, int port, Uint8List key) async {
    if (key.length != directHevcTcpKeyLength) {
      throw const FormatException('Invalid TCP video channel key');
    }
    final connection = DirectHevcTcpConnection._(await Socket.connect(address, port, timeout: _handshakeTimeout));
    try {
      await connection._authenticate(key, isClient: true).timeout(_handshakeTimeout);
      return connection;
    } catch (_) {
      await connection.close();
      rethrow;
    }
  }

  /// Checks possession of the shared secret before exchanging frames.
  Future<void> _authenticate(Uint8List key, {required bool isClient}) async {
    final hmac = Hmac(sha256, key);
    final viewerProof = hmac.convert('punk-direct-tcp-v1-viewer'.codeUnits);
    final hostProof = hmac.convert('punk-direct-tcp-v1-host'.codeUnits);
    if (isClient) {
      _socket.add(viewerProof.bytes);
      await _socket.flush();
    }
    final expected = isClient ? hostProof.bytes : viewerProof.bytes;
    final received = await _read(expected.length);
    var difference = 0;
    for (var index = 0; index < expected.length; index++) {
      difference |= received[index] ^ expected[index];
    }
    if (difference != 0) {
      throw const FormatException('TCP video channel authentication failed');
    }
    if (!isClient) {
      _socket.add(hostProof.bytes);
      await _socket.flush();
    }
  }

  /// Writes a complete access unit with its timing metadata.
  Future<void> send(NativeHevcFrame frame) async {
    final header = ByteData(_headerBytes)
      ..setUint32(0, frame.data.length)
      ..setUint32(4, frame.sequence)
      ..setUint32(8, frame.keyFrame ? 1 : 0)
      ..setInt64(12, frame.timestampUs);
    _socket.add(header.buffer.asUint8List());
    _socket.add(frame.data);
    await _socket.flush();
  }

  /// Decodes bounded frames until the peer disconnects.
  Stream<NativeHevcFrame> readFrames({
    int Function()? nowUs,
    void Function(int sequence, int size, bool keyFrame, int firstUs)? onHeader,
  }) async* {
    int? firstUs;
    void markFirstByte() => firstUs = nowUs!();
    while (true) {
      final header = ByteData.sublistView(await _read(_headerBytes, nowUs == null ? null : markFirstByte));
      final length = header.getUint32(0);
      final sequence = header.getUint32(4);
      final flags = header.getUint32(8);
      final timestampUs = header.getInt64(12);
      if (length == 0 || length > maxNativeHevcFrameBytes || sequence == 0 || flags > 1 || timestampUs < 0) {
        throw const FormatException('Invalid TCP video frame');
      }
      if (firstUs != null) {
        onHeader?.call(sequence, length, flags == 1, firstUs!);
      }
      yield (sequence: sequence, timestampUs: timestampUs, keyFrame: flags == 1, data: await _read(length));
    }
  }

  /// Observes socket closure on the sending side.
  Future<void> waitForViewerDisconnect() async {
    await _read(1);
    throw const FormatException('Unexpected data on TCP video channel');
  }

  /// Fills a fixed-size buffer across TCP chunk boundaries.
  Future<Uint8List> _read(int length, [void Function()? onFirstByte]) async {
    final data = Uint8List(length);
    var written = 0;
    while (written < length) {
      if (_chunkOffset == _chunk.length) {
        if (!await _chunks.moveNext()) {
          throw const FormatException('TCP video channel closed');
        }
        _chunk = _chunks.current;
        _chunkOffset = 0;
      }
      if (written == 0) onFirstByte?.call();
      final count = min(length - written, _chunk.length - _chunkOffset);
      data.setRange(written, written + count, _chunk, _chunkOffset);
      written += count;
      _chunkOffset += count;
    }
    return data;
  }

  /// Stops further transfers and releases the socket once.
  Future<void> close() => _closing ??= _close();

  /// Cancels pending reads and destroys the underlying transport.
  Future<void> _close() async {
    _socket.destroy();
    await _chunks.cancel();
  }
}
