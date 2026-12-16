part of 'lan_desktop_platform.dart';

/// Owns the advertised invitation, input queue and active capture.
final class _LanHostSession implements BackgroundHostSession {
  _LanHostSession(this._platform, this._discovery, this._releaseDisplay, this._onInvitationChanged, this._deviceId);

  /// Capture and input adapter for this host.
  final LanDesktopPlatform _platform;

  /// Publisher of the current invitation endpoint.
  final LanDiscovery? _discovery;

  /// Optional cleanup for a temporary display.
  final Future<void> Function()? _releaseDisplay;

  /// Notifies observers after issuing a fresh invitation.
  final VoidCallback? _onInvitationChanged;

  /// Public installation identity for discovery.
  final String? _deviceId;

  /// Serializes peer setup and teardown.
  final _lifecycle = Lock();

  /// Preserves event order across asynchronous native input calls.
  final _inputQueue = Lock();

  /// Owns the listening endpoint and single-use invitation.
  late final SignalHost signaling;

  /// Lifetime of the pinned display observation.
  StreamSubscription<void>? _targetChanges;

  /// A viewer releases only the display it requested, never the standby desktop.
  ({MediaHostSession media, Future<void> Function()? releaseDisplay})? _active;

  /// Shared completion for concurrent shutdown requests.
  Future<void>? _closing;

  /// Whether incoming commands may still reach the target.
  bool _acceptInput = false;

  /// Held across viewer disconnects, never across hosting sessions.
  BackgroundHostAdapter? _background;

  @override
  bool? get backgroundHosting => _platform.backgroundHost == null ? null : _background != null;

  @override
  Future<void> setBackgroundHosting(bool enabled) => _lifecycle.synchronized(() async {
    final adapter = _platform.backgroundHost;
    if (_closing != null || adapter == null || enabled == backgroundHosting) return;
    if (_active != null) throw BackgroundHostFailure.viewerConnected;
    if (!enabled) return _stopBackground();
    try {
      await adapter.start();
      _background = adapter;
    } catch (_) {
      await adapter.stop();
      rethrow;
    }
  });

  Future<void> _stopBackground() async {
    final adapter = _background;
    if (adapter == null) return;
    await adapter.stop();
    _background = null;
  }

  @override
  PairingInvitation get invitation => signaling.invitation;

  /// Publishes the current endpoint without its invitation secret.
  void advertise() => _discovery?.advertise(
    name: _platform.localName,
    address: invitation.endpoint.host,
    port: invitation.endpoint.port,
    deviceId: _deviceId,
  );

  @override
  Future<void> close() => _closing ??= _close();

  /// Ends the peer session if the target becomes unavailable.
  void watchTarget(Stream<void>? events) {
    _targetChanges = events?.listen((_) => _connectionLost(), onError: (Object error, StackTrace stack) => _connectionLost());
  }

  /// Withdraws the endpoint and waits for input and capture cleanup.
  Future<void> _close() async {
    _acceptInput = false;
    _discovery?.stopAdvertising();
    try {
      await Future.wait([signaling.close(), if (_targetChanges case final changes?) changes.cancel()]);
    } finally {
      await _lifecycle.synchronized(() async {
        try {
          await _closePeer();
        } finally {
          await _stopBackground();
        }
      });
    }
  }

  /// Binds input to capture geometry and negotiates one authorized viewer.
  Future<String> acceptOffer(String offer, StreamProfile profile, StreamDisplayMode? displayMode, StreamDesktopSize? desktopSize) =>
      _lifecycle.synchronized(() async {
        if (_closing != null) throw StateError('Hosting ended');
        // Only automatic and current-screen requests can use the standby desktop.
        final background = displayMode == null || displayMode == StreamDisplayMode.existing ? _background : null;
        final releaseDisplay = background == null ? _releaseDisplay : null;
        try {
          final display = background != null
              ? await background.attach()
              : await _platform.pinInputTarget(
                  desktopSize ?? (width: profile.width, height: profile.height),
                  displayMode ?? StreamDisplayMode.primary,
                  refreshRate: profile.fps > 60 ? profile.fps : 60,
                );
          final session = await DesktopMedia(screen: display).accept(
            offer,
            width: profile.width,
            height: profile.height,
            fps: profile.fps,
            directTcpAddress: _platform.supportsDirectVideo ? InternetAddress(invitation.endpoint.host) : null,
            onInput: _onInput,
            onClosed: _connectionLost,
          );
          if (_closing != null) {
            await session.close();
            throw StateError('Hosting ended');
          }
          _active = (media: session, releaseDisplay: releaseDisplay);
          _acceptInput = true;
          return session.answer;
        } catch (_) {
          try {
            await _platform.clearInputTarget();
          } finally {
            await releaseDisplay?.call();
          }
          rethrow;
        }
      });

  /// Stops input immediately and schedules serialized cleanup.
  void _connectionLost() {
    _acceptInput = false;
    _observe(_lifecycle.synchronized(_closePeer));
  }

  /// Releases the current viewer and renews the invitation if still hosting.
  Future<void> _closePeer() async {
    _acceptInput = false;
    final session = _active;
    _active = null;
    if (session == null) return;
    try {
      await _inputQueue.synchronized(_platform.clearInputTarget);
    } finally {
      try {
        await session.media.close();
      } finally {
        await session.releaseDisplay?.call();
      }
    }
    if (_closing == null && signaling.rearm()) {
      advertise();
      _onInvitationChanged?.call();
    }
  }

  /// Queues valid commands while the target is active.
  void _onInput(String payload) {
    final input = RemoteInput.decode(payload);
    if (!_acceptInput || input == null) return;
    _observe(
      _inputQueue.synchronized(() async {
        if (!_acceptInput) return;
        try {
          await _platform.applyInput(input);
        } catch (_) {
          _connectionLost();
          rethrow;
        }
      }),
    );
  }

  /// Reports asynchronous input failures without exposing payloads.
  void _observe(Future<void> operation) {
    unawaited(
      operation.catchError((Object error, StackTrace stackTrace) {
        stderr.writeln('Remote input failed (${error.runtimeType})\n$stackTrace');
      }),
    );
  }
}
