part of 'desktop_media.dart';

const _inputLabel = 'input';

ClipboardSync _bindClipboard(RTCDataChannel channel, bool Function() isOpen) {
  final sync = ClipboardSync(
    readText: () async =>
        isOpen() ? (await Clipboard.getData(Clipboard.kTextPlain))?.text : null,
    writeText: (text) async {
      if (isOpen()) await Clipboard.setData(ClipboardData(text: text));
    },
    send: (message) async {
      if (!isOpen() ||
          channel.state != RTCDataChannelState.RTCDataChannelOpen ||
          (channel.bufferedAmount ?? 0) >= 64 * 1024) {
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
    if (isOpen() && !message.isBinary) sync.receive(message.text);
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

  final RTCPeerConnection peer;
  final void Function() onClosed;
  final Future<void> Function() release;
  final _closed = Completer<void>();
  bool _isClosing = false;

  bool get isOpen => !_isClosing;

  void watchInput(RTCDataChannel input) {
    input.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelClosed) {
        connectionLost();
      }
    };
  }

  void connectionLost() {
    if (!isOpen) return;
    unawaited(
      close().catchError((Object error, StackTrace stack) {
        _reportMediaError(error, stack, 'Закрытие оборванного сеанса WebRTC');
      }),
    );
    onClosed();
  }

  Future<void> close() {
    if (!_isClosing) {
      _isClosing = true;
      peer.onConnectionState = null;
      peer.onDataChannel = null;
      peer.onAddStream = null;
      peer.onSelectedCandidatePairChanged = null;
      _closed.complete(_disposePeer(peer, release));
    }
    return _closed.future;
  }
}

Future<void> _disposePeer(
  RTCPeerConnection peer,
  Future<void> Function()? release,
) async {
  try {
    try {
      // Плагин снимает наблюдателей в dispose и удаляет нативный объект в close
      await peer.dispose();
    } finally {
      await peer.close();
    }
  } finally {
    await release?.call();
  }
}

void _reportMediaError(Object error, StackTrace stack, String action) {
  FlutterError.reportError(
    FlutterErrorDetails(
      exception: error,
      stack: stack,
      library: 'Punk Stream Hopper',
      context: ErrorDescription(action),
    ),
  );
}
