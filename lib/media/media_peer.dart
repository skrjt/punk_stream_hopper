part of 'desktop_media.dart';

/// Reliable channel for input events and stream commands.
const _inputLabel = 'input';

/// Owns a WebRTC connection and its dependent cleanup.
final class _MediaPeer {
  _MediaPeer(this.peer, {required this.onClosed, required this.release}) {
    peer.onConnectionState = (state) {
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
          connectionLost();
        default:
          break;
      }
    };
  }

  /// Connection whose callbacks are bound to this lifetime.
  final RTCPeerConnection peer;

  /// Reports unexpected connection loss once.
  final void Function() onClosed;

  /// Completes dependent resource cleanup after peer teardown.
  final Future<void> Function() release;

  /// Shared result of the first close request.
  Completer<void>? _closing;

  /// Whether channel callbacks may still act on the peer.
  bool get isOpen => _closing == null;

  /// Connects clipboard exchange to the open channel lifetime.
  ClipboardSync bindClipboard(RTCDataChannel channel) {
    final sync = ClipboardSync(
      readText: () async => isOpen ? (await Clipboard.getData(Clipboard.kTextPlain))?.text : null,
      writeText: (text) async {
        if (isOpen) await Clipboard.setData(ClipboardData(text: text));
      },
      send: (message) async {
        if (!isOpen || channel.state != RTCDataChannelState.RTCDataChannelOpen || (channel.bufferedAmount ?? 0) >= 64 * 1024) {
          return false;
        }
        try {
          await channel.send(RTCDataChannelMessage(message));
          return true;
        } on Exception {
          return false;
        }
      },
    );
    channel.onMessage = (message) {
      if (isOpen && !message.isBinary) sync.receive(message.text);
    };
    channel.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelClosed) {
        sync.close();
        channel.onMessage = null;
        channel.onDataChannelState = null;
      }
    };
    return sync;
  }

  /// Treats closure of a required data channel as connection loss.
  void watchInput(RTCDataChannel input) {
    input.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelClosed) {
        connectionLost();
      }
    };
  }

  /// Starts cleanup and reports an unexpected disconnection.
  void connectionLost() {
    if (!isOpen) return;
    unawaited(
      close().catchError((Object error, StackTrace stack) {
        reportError(error, stack, 'Closing an interrupted WebRTC session');
      }),
    );
    onClosed();
  }

  /// Detaches callbacks and waits for peer and resource disposal.
  Future<void> close() {
    final closing = _closing;
    if (closing != null) return closing.future;
    final done = _closing = Completer<void>();
    peer.onConnectionState = null;
    peer.onDataChannel = null;
    peer.onAddStream = null;
    peer.onSelectedCandidatePairChanged = null;
    done.complete(_disposePeer(peer, release));
    return done.future;
  }

  /// Releases native resources even if observer cleanup fails.
  static Future<void> _disposePeer(RTCPeerConnection peer, Future<void> Function()? release) async {
    try {
      try {
        // The plugin detaches observers in dispose and destroys the native peer in close.
        await peer.dispose();
      } finally {
        await peer.close();
      }
    } finally {
      await release?.call();
    }
  }

  /// Reports an asynchronous failure with its media operation context.
  static void reportError(Object error, StackTrace stack, String action) {
    FlutterError.reportError(
      FlutterErrorDetails(exception: error, stack: stack, library: 'Punk Stream Hopper', context: ErrorDescription(action)),
    );
  }

  /// Reports cleanup errors without masking the original setup failure.
  static Future<void> disposeAfterSetupError(RTCPeerConnection peer, Future<void> Function()? release) async {
    try {
      await _disposePeer(peer, release);
    } catch (error, stack) {
      reportError(error, stack, 'Releasing resources after WebRTC failure');
    }
  }

  /// Decodes bounded JSON and ignores malformed control messages.
  static Object? decodeControl(String payload, {int maxLength = 128}) {
    if (payload.length > maxLength) return null;
    try {
      return jsonDecode(payload);
    } on FormatException {
      return null;
    }
  }
}
