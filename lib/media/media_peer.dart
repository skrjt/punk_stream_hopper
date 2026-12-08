part of 'desktop_media.dart';

const _inputLabel = 'input';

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
