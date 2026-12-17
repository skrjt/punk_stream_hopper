import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart' show LanPairingException;
import 'package:synchronized/synchronized.dart';

import 'desktop_client_session.dart';
import 'desktop_controller.dart';
import 'paired_device.dart';
import 'pairing_gateway.dart';
import 'viewer_quality.dart';

/// Coordinates incoming and outgoing sessions for the desktop workspace.
final class DesktopSessionController extends DesktopController {
  DesktopSessionController({required this._platform, required this._fullscreen, this.readMonitor, this.systemKeys}) {
    _discovery = _platform.devices.listen(_updateDevices, onError: _discoveryFailed);
  }

  @override
  final Future<ViewerMonitor?> Function()? readMonitor;

  @override
  final Stream<KeyboardInput>? systemKeys;

  /// Access to local hosting, discovery and outgoing connections.
  final RemoteDesktopPlatform<DesktopClientSession> _platform;

  /// Applies window changes and completes when the OS accepts them.
  final Future<void> Function(bool) _fullscreen;

  /// Serializes viewer connection, shutdown and window transitions.
  final _clientOperations = Lock();

  /// Prevents overlap between broadcast startup and shutdown.
  final _hostOperations = Lock();

  /// Quality policy owned by the current streaming session.
  ViewerQuality? _quality;

  /// Subscription to nearby host changes.
  late final StreamSubscription<List<DiscoveredPeer>> _discovery;

  /// Current outgoing connection, if established.
  DesktopClientSession? _client;

  /// Active local broadcast.
  HostSession? _host;

  /// Pending approval and the reply awaited by its requester.
  ({PairingRequest request, Completer<bool> decision})? _pairing;

  /// Latest visible hosts in discovery order.
  List<DiscoveredPeer> _devices = const [];

  /// One outgoing connection may be waiting for a specific paired host.
  ({String id, Completer<void> ready})? _waking;

  /// Whether an outgoing handshake is in progress.
  bool _isConnecting = false;

  /// Last confirmed window mode.
  bool _isFullscreen = false;

  /// User preference for the statistics overlay.
  StreamStatisticsMode _statisticsMode = StreamStatisticsMode.full;

  /// Clipboard preference retained across connections.
  bool _clipboardSyncEnabled = true;

  /// Most capture paths already include the host pointer in the video.
  bool _hideLocalCursor = true;

  /// Whether shutdown has begun and notifications must stop.
  bool _closed = false;

  /// Whether the viewer can currently receive focus.
  bool _viewerActive = true;

  /// User consent to lower background quality.
  bool _reduceQualityWhenUnfocused = false;

  /// Selection retained when there is no active quality controller.
  StreamProfile? _lastProfile;

  /// Session feedback taking precedence over persistent warnings.
  DesktopStatus? _status;

  @override
  String get localName => _platform.localName;

  @override
  String? get hostInvitation => _host?.invitation.code;

  @override
  PairingRequest? get pairingRequest => _pairing?.request;

  @override
  List<DiscoveredPeer> get devices => _devices;

  /// Older adapters may not expose saved devices.
  PairedDeviceGateway? get _pairedDevices => switch (_platform) {
    final PairedDeviceGateway gateway => gateway,
    _ => null,
  };

  @override
  List<PairedDevice> get offlineDevices => _pairedDevices?.offlineDevices(_devices) ?? const [];

  @override
  String? platformFor(String address) => _pairedDevices?.platformFor(address);

  @override
  String? pairedDeviceId(String address) => _pairedDevices?.pairedDeviceId(address);

  @override
  Future<void> forgetDevice(String id) => _hostOperations.synchronized(() async {
    if (_closed) return;
    if (isWaking(id)) cancelWake();
    try {
      await _pairedDevices?.forgetDevice(id);
      _status = null;
    } catch (error, stackTrace) {
      _recordFailure(DesktopEvent.forgetFailed, error, stackTrace);
    }
    _notify();
  });

  @override
  bool isWaking(String id) => _waking?.id == id;

  @override
  void cancelWake() {
    final pending = _waking;
    _waking = null;
    if (pending != null && !pending.ready.isCompleted) pending.ready.complete();
  }

  /// Never select a different computer by its name or the previous IP address.
  String? _currentEndpoint(String id) {
    final gateway = _pairedDevices;
    for (final device in _devices) {
      if (gateway?.pairedDeviceId(device.address) == id) return device.address;
    }
    return null;
  }

  @override
  Future<void> connectSavedDevice(String id, String address, StreamDesktopSize desktopSize, {int? monitorFps}) =>
      _connect(null, monitorFps, (onClosed) async {
        final gateway = _pairedDevices;
        final pairing = _pairingGateway;
        if (gateway == null || pairing == null) throw WakeFailure.network;
        final endpoint = await _resolveSavedDevice(gateway, id, address);
        return pairing.connectDiscovered(
          endpoint,
          options: (
            profile: _connectionProfile(null, desktopSize, monitorFps),
            desktopSize: desktopSize,
            tcpOnly: false,
            lanOnly: false,
            cancelPairing: null,
          ),
          confirm: (_) async => false,
          onClosed: onClosed,
        );
      });

  /// Waits for the usual discovery heartbeat, including announcements during send.
  Future<String> _resolveSavedDevice(PairedDeviceGateway gateway, String id, String address) async {
    final endpoint = _currentEndpoint(id);
    if (endpoint != null) return endpoint;
    final ready = Completer<void>();
    _waking = (id: id, ready: ready);
    _notify();
    try {
      final send = gateway.wakeDevice(id, address).then((sent) {
        if (!sent && !ready.isCompleted) throw WakeFailure.network;
        return ready.future;
      });
      await Future.any([ready.future, send]).timeout(const Duration(seconds: 20));
      if (_closed || _waking == null) throw const LanPairingException.cancelledByViewer();
      return _currentEndpoint(id) ?? (throw WakeFailure.timeout);
    } on IOException {
      throw WakeFailure.network;
    } on TimeoutException {
      throw WakeFailure.timeout;
    } finally {
      _waking = null;
      _notify();
    }
  }

  @override
  bool get isConnecting => _isConnecting;

  @override
  bool get isConnected => _client != null;

  @override
  bool get isFullscreen => _isFullscreen;

  @override
  DesktopStatus? get statusMessage =>
      _status ?? (_pairingGateway?.hasTemporaryTrust == true ? const DesktopStatus(DesktopEvent.temporaryTrust) : null);

  /// Optional support for pairing and saved trust.
  PairingGateway? get _pairingGateway => switch (_platform) {
    final PairingGateway gateway => gateway,
    _ => null,
  };

  @override
  double? get remoteAspectRatio => _client?.aspectRatioChanges.value;

  /// Current connection with media controls, when supported.
  StreamingSession? get _viewer => switch (_client) {
    final StreamingSession session => session,
    _ => null,
  };

  @override
  ValueListenable<StreamDiagnostics?>? get streamDiagnostics => _viewer?.streamDiagnostics;

  @override
  StreamStatisticsMode get statisticsMode => _statisticsMode;

  @override
  bool get reduceQualityWhenUnfocused => _reduceQualityWhenUnfocused;

  @override
  bool get backgroundQualityRequested => _quality?.backgroundRequested ?? false;

  @override
  int? get automaticStreamFps => _quality?.automaticFps;

  @override
  int? get automaticFrameRateLimit => _quality?.automaticLimit;

  @override
  StreamProfile? get fixedStreamProfile => _viewer?.fixedStreamProfile;

  @override
  StreamProfile? get requestedStreamProfile => _quality == null ? _lastProfile : _quality?.profile;

  @override
  StreamDesktopSize? get requestedDesktopSize => _viewer?.requestedDesktopSize;

  @override
  StreamDesktopSize? get actualDesktopSize => _viewer?.actualDesktopSize;

  @override
  StreamProfile? get targetStreamProfile => _quality?.target ?? requestedStreamProfile;

  @override
  bool get clipboardSyncEnabled => _clipboardSyncEnabled;

  @override
  bool get hideLocalCursor => _hideLocalCursor;

  @override
  void decidePairing(bool approved) {
    final decision = _pairing?.decision;
    if (decision != null && !decision.isCompleted) {
      decision.complete(approved);
    }
  }

  @override
  void setStatisticsMode(StreamStatisticsMode mode) {
    if (_statisticsMode == mode) return;
    _statisticsMode = mode;
    _notify();
  }

  @override
  void setClipboardSyncEnabled(bool enabled) {
    if (_clipboardSyncEnabled == enabled) return;
    _clipboardSyncEnabled = enabled;
    _viewer?.setClipboardSyncEnabled(enabled);
    _notify();
  }

  @override
  void setHideLocalCursor(bool enabled) {
    if (_hideLocalCursor == enabled) return;
    _hideLocalCursor = enabled;
    _notify();
  }

  @override
  void setReduceQualityWhenUnfocused(bool enabled) {
    if (_closed || _reduceQualityWhenUnfocused == enabled) return;
    _reduceQualityWhenUnfocused = enabled;
    _syncFocus();
    _notify();
  }

  @override
  Future<void> updateStreamProfile(StreamProfile? profile) async {
    final quality = _quality;
    if (quality == null) throw StateError('Settings require an active session');
    final limited = await quality.select(profile);
    if (!identical(quality, _quality)) return;
    _status = limited == null ? null : DesktopStatus(DesktopEvent.sourceLimit, limit: limited);
    _notify();
  }

  /// Updates viewer focus without changing the quality of hosted sessions.
  void setViewerActive(bool active) {
    if (_closed || _viewerActive == active) return;
    _viewerActive = active;
    _syncFocus();
    _notify();
  }

  /// Applies focus and preferences together to the active viewer.
  void _syncFocus() => _quality?.setFocus(active: _viewerActive, reduceWhenUnfocused: _reduceQualityWhenUnfocused);

  @override
  Future<void> startHosting() => _hostOperations.synchronized(() async {
    if (_closed || _host != null) return;
    final host = _platform.host;
    if (host == null) {
      _status = const DesktopStatus(DesktopEvent.viewerOnly);
      _notify();
      return;
    }
    try {
      _host = await switch (host) {
        DiscoverableHost() => host.startDiscoverableHosting(approve: _approvePairing, onInvitationChanged: _notify),
        _ => host.startHosting(automaticStreamProfile),
      };
      _status = null;
    } catch (error, stackTrace) {
      _recordFailure(DesktopEvent.startFailed, error, stackTrace);
    }
    _notify();
  });

  @override
  Future<void> stopHosting() => _hostOperations.synchronized(() async {
    try {
      await _closeHost();
    } catch (error, stackTrace) {
      _recordFailure(DesktopEvent.stopFailed, error, stackTrace);
    }
    _notify();
  });

  /// Resolve Auto for signaling while preserving the original selection for settings.
  static StreamProfile? _connectionProfile(StreamProfile? profile, StreamDesktopSize? desktop, int? monitorFps) {
    if (profile != null || monitorFps == null) return profile;
    return (
      width: desktop?.width ?? automaticStreamProfile.width,
      height: desktop?.height ?? automaticStreamProfile.height,
      fps: monitorFps,
    );
  }

  @override
  Future<void> connect(
    String invitation, {
    StreamProfile? profile,
    int? monitorFps,
    Future<void>? cancelPairing,
    StreamDesktopSize? desktopSize,
    bool tcpOnly = false,
    bool lanOnly = false,
    Future<bool> Function(String code)? confirm,
  }) => _connect(profile, monitorFps, (onClosed) {
    final parsed = PairingInvitation.parse(invitation);
    final platform = _pairingGateway;
    if (platform != null) {
      return platform.connectInvited(
        parsed,
        options: (
          profile: _connectionProfile(profile, desktopSize, monitorFps),
          desktopSize: desktopSize,
          tcpOnly: tcpOnly,
          lanOnly: lanOnly,
          cancelPairing: cancelPairing,
        ),
        confirm: confirm,
        onClosed: onClosed,
      );
    }
    if (tcpOnly || lanOnly) {
      throw UnsupportedError(tcpOnly ? 'TCP mode is unavailable on this platform' : 'Local routing is unavailable on this platform');
    }
    return _platform.connect(parsed, profile: _connectionProfile(profile, desktopSize, monitorFps), onClosed: onClosed);
  });

  @override
  bool isTrustedDiscovered(String address) => _pairingGateway?.isTrustedDiscovered(address) ?? false;

  @override
  Future<void> connectDiscovered(
    String address, {
    StreamProfile? profile,
    int? monitorFps,
    Future<void>? cancelPairing,
    StreamDesktopSize? desktopSize,
    bool tcpOnly = false,
    bool lanOnly = false,
    required Future<bool> Function(String code) confirm,
  }) => _connect(profile, monitorFps, (onClosed) async {
    final platform = _pairingGateway;
    if (platform == null) {
      throw StateError('Connecting through discovery is unavailable');
    }
    final gateway = _pairedDevices;
    final id = gateway?.pairedDeviceId(address);
    Future<DesktopClientSession> open(String endpoint) => platform.connectDiscovered(
      endpoint,
      options: (
        profile: _connectionProfile(profile, desktopSize, monitorFps),
        desktopSize: desktopSize,
        tcpOnly: tcpOnly,
        lanOnly: lanOnly,
        cancelPairing: cancelPairing,
      ),
      confirm: confirm,
      onClosed: onClosed,
    );
    try {
      return await open(address);
    } catch (error) {
      // The Mac may have gone to sleep just before its last announcement expired.
      // Only retry a lost network connection, never a rejected pairing.
      if (_closed || gateway == null || id == null || (error is! SocketException && error is! TimeoutException)) rethrow;
      final adapter = offlineDevices.where((device) => device.id == id).firstOrNull?.wakeAddress;
      if (adapter == null) rethrow;
      return open(await _resolveSavedDevice(gateway, id, adapter));
    }
  });

  /// Runs one outgoing attempt and reports failure to observers.
  Future<void> _connect(StreamProfile? profile, int? monitorFps, Future<DesktopClientSession> Function(VoidCallback onClosed) open) =>
      _clientOperations.synchronized(() async {
        if (_closed || _client != null) return;
        _isConnecting = true;
        _status = null;
        _notify();
        try {
          await _openClient(open, profile, monitorFps);
        } catch (error, stackTrace) {
          if (error is LanPairingException && error.cancelledByViewer) return;
          _recordFailure(DesktopEvent.connectFailed, error, stackTrace);
        } finally {
          _isConnecting = false;
          _notify();
        }
      });

  @override
  Future<void> disconnect() => _clientOperations.synchronized(() async {
    try {
      await _closeClient();
    } catch (error, stackTrace) {
      _recordFailure(DesktopEvent.sessionFailed, error, stackTrace);
    }
  });

  @override
  Future<void> setFullscreen(bool enabled) => _clientOperations.synchronized(() async {
    if (_closed || (_client == null && enabled)) return;
    try {
      await _applyFullscreen(enabled);
    } catch (error, stackTrace) {
      _recordFailure(DesktopEvent.fullscreenFailed, error, stackTrace);
    }
    _notify();
  });

  @override
  Widget buildSurface() => _client?.buildSurface() ?? const SizedBox.shrink();

  @override
  void pointerMove(double x, double y) => _client?.sendInput(MovePointer(x, y));

  @override
  void pointerButton(int button, bool pressed, double x, double y) =>
      _client?.sendInput(PointerButton(button: button, pressed: pressed, x: x, y: y));

  @override
  void scroll(double dx, double dy) => _client?.sendInput(ScrollInput(dx, dy));

  @override
  void key(int usbHidUsage, bool pressed) => _client?.sendInput(KeyboardInput(usbHidUsage, pressed: pressed));

  @override
  void releaseInput() => _client?.sendInput(const ReleaseInput());

  /// Stops both sessions and releases network resources.
  Future<void> shutdown() async {
    if (_closed) return;
    _closed = true;
    cancelWake();
    try {
      await Future.wait([_discovery.cancel(), _clientOperations.synchronized(_closeClient), _hostOperations.synchronized(_closeHost)]);
    } finally {
      await _platform.close();
    }
  }

  /// Adopts a new session unless shutdown started during negotiation.
  Future<void> _openClient(
    Future<DesktopClientSession> Function(VoidCallback onClosed) open,
    StreamProfile? profile,
    int? monitorFps,
  ) async {
    DesktopClientSession? owner;
    final session = await open(() {
      unawaited(
        _clientOperations
            .synchronized(() async {
              if (owner == null || !identical(owner, _client)) return;
              _status = const DesktopStatus(DesktopEvent.sessionEnded);
              await _closeClient();
            })
            .catchError((Object error, StackTrace stackTrace) {
              _recordFailure(DesktopEvent.sessionEnded, error, stackTrace);
            }),
      );
    });
    owner = session;
    if (_closed) {
      await session.close();
      return;
    }
    _client = session;
    session.aspectRatioChanges.addListener(_notify);
    if (session is StreamingSession) {
      session.setClipboardSyncEnabled(_clipboardSyncEnabled);
      _quality = ViewerQuality(session, profile, monitorFps: monitorFps, onChanged: _notify);
      if (!_viewerActive) _syncFocus();
    } else {
      _lastProfile = profile;
    }
  }

  /// Detaches observers and releases input before leaving fullscreen.
  Future<void> _closeClient() async {
    final session = _client;
    if (session == null) return;
    _client = null;
    _lastProfile = requestedStreamProfile;
    _quality?.close();
    _quality = null;
    session.aspectRatioChanges.removeListener(_notify);
    session.sendInput(const ReleaseInput());
    _notify();
    try {
      await session.close();
    } finally {
      await _applyFullscreen(false);
      _notify();
    }
  }

  /// Rejects pending approval and stops accepting viewers.
  Future<void> _closeHost() async {
    final host = _host;
    _host = null;
    decidePairing(false);
    await host?.close();
  }

  /// Waits for a single decision and denies concurrent or expired requests.
  Future<bool> _approvePairing(PairingRequest request) async {
    if (_closed || _host == null || _pairing != null) return false;
    final decision = Completer<bool>();
    _pairing = (request: request, decision: decision);
    _notify();
    try {
      // Let the host return a timeout. Returning false here would report a denial.
      return await Future.any([decision.future, request.ended.then((_) => false)]).timeout(const Duration(seconds: 45));
    } finally {
      _pairing = null;
      _notify();
    }
  }

  /// Publishes the new mode only after the platform accepts it.
  Future<void> _applyFullscreen(bool enabled) async {
    if (_isFullscreen == enabled) return;
    await _fullscreen(enabled);
    _isFullscreen = enabled;
  }

  /// Replaces the visible host snapshot.
  void _updateDevices(List<DiscoveredPeer> values) {
    _devices = values;
    final pending = _waking;
    if (pending != null && !pending.ready.isCompleted && _currentEndpoint(pending.id) != null) {
      pending.ready.complete();
    }
    _notify();
  }

  /// Reports discovery loss while keeping invitation access available.
  void _discoveryFailed(Object error, StackTrace stackTrace) => _recordFailure(DesktopEvent.discoveryFailed, error, stackTrace);

  /// Retains the cause for localized feedback without exposing raw errors.
  void _recordFailure(DesktopEvent event, Object error, StackTrace stackTrace) {
    _status = DesktopStatus(event, error: error);
    stderr.writeln('$event (${error.runtimeType})\n$stackTrace');
    _notify();
  }

  /// Publishes state changes until shutdown begins.
  void _notify() {
    if (!_closed) notifyListeners();
  }
}
