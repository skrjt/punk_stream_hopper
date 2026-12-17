import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';
import 'package:synchronized/synchronized.dart';

import '../media/desktop_media.dart';
import '../media/media_failure.dart';
import '../platform/native_hevc_controls.dart';
import 'background_host.dart';
import 'desktop_client_session.dart';
import 'device_trust_store.dart';
import 'paired_device.dart';
import 'pairing_gateway.dart';

part 'lan_host_session.dart';

/// Coordinates LAN discovery, hosting and viewing for a desktop adapter.
abstract class LanDesktopPlatform
    implements RemoteDesktopPlatform<MediaDesktopClientSession>, PairingGateway, DiscoverableHost, PairedDeviceGateway {
  LanDesktopPlatform({
    required this._discovery,
    required this._inputTarget,
    this._trust,
    this._viewerDisplay,
    this._prepare,
    this._prepareMedia,
    this._routeSource,
    this._releaseDisplay,
    this._targetLost,
    this.backgroundHost,
  });

  /// Optional user-session operations provided by the native adapter.
  final BackgroundHostAdapter? backgroundHost;

  /// Native input operations bound once for the lifetime of the adapter.
  final ({
    Future<void> Function(double, double) move,
    Future<void> Function(int, bool, double, double) button,
    Future<void> Function(double, double) scroll,
    Future<void> Function(int, bool) key,
    Future<void> Function() releaseAll,
  })
  _inputTarget;

  /// Optional preflight for capture permissions.
  final Future<void> Function()? _prepare;

  /// Checks services required for both hosting and viewing.
  final Future<void> Function()? _prepareMedia;

  /// Optional platform lookup of the local address selected for media.
  final Future<String?> Function(Uri endpoint)? _routeSource;

  /// Releases display resources after capture ends or fails.
  final Future<void> Function()? _releaseDisplay;

  /// Subscribes to invalidation of the pinned capture target.
  final Stream<void> Function()? _targetLost;

  /// Local announcements and observations, when available.
  final LanDiscovery? _discovery;

  /// Device identity and authenticated peers.
  final DeviceTrustStore? _trust;

  /// Physical viewer dimensions at connection time.
  final Size? Function()? _viewerDisplay;

  @override
  String get localName => Platform.localHostname;

  @override
  Stream<List<DiscoveredPeer>> get devices => _discovery?.devices ?? const Stream.empty();

  @override
  HostGateway get host => this;

  @override
  bool get hasTemporaryTrust => _trust?.isPersistent == false;

  /// Selects the capture source and binds input to the same geometry.
  Future<ScreenCaptureSource> pinInputTarget(StreamDesktopSize size, {required int refreshRate});

  /// Dispatches a validated remote command to the native target.
  Future<void> applyInput(RemoteInput input) => switch (input) {
    MovePointer(:final x, :final y) => _inputTarget.move(x, y),
    PointerButton(:final button, :final pressed, :final x, :final y) => _inputTarget.button(button, pressed, x, y),
    ScrollInput(:final dx, :final dy) => _inputTarget.scroll(dx, dy),
    KeyboardInput(:final usage, :final pressed) => _inputTarget.key(usage, pressed),
    ReleaseInput() => _inputTarget.releaseAll(),
  };

  /// Releases held input and detaches the target even after capture failure.
  Future<void> clearInputTarget();

  /// Optional address shared only in a protected pairing response.
  Future<WakeOnLan?> wakeTarget(String network) async => null;

  /// Whether this host supports direct HEVC video in addition to WebRTC.
  bool get supportsDirectVideo => false;

  /// Keeps WebRTC as the default on hosts with optional HEVC encoders.
  Future<NativeHevcMode> _captureMode() async {
    if (Platform.isMacOS) return NativeHevcMode.automatic;
    final capture = NativeHevcCapture.current;
    return capture != null && await capture.isAvailable() ? NativeHevcMode.highFrameRate : NativeHevcMode.disabled;
  }

  /// Requires compatible native codecs at both ends before creating an offer.
  Future<bool> _useNativeHevc(PairingInvitation invitation, StreamProfile profile) async {
    final decoder = NativeHevcDecoder.current;
    final highFrameRate = profile.fps > 60;
    if (decoder == null || (!Platform.isWindows && !highFrameRate)) return false;
    if (!await SignalClient.supportsNativeHevc(invitation, highFrameRate: highFrameRate)) return false;
    return decoder.supports(width: profile.width, height: profile.height, fps: profile.fps);
  }

  @override
  Future<HostSession> startHosting(StreamProfile profile) => _openHost(profile);

  @override
  Future<HostSession> startDiscoverableHosting({
    required Future<bool> Function(LanPairingRequest) approve,
    required VoidCallback onInvitationChanged,
  }) => _openHost(automaticStreamProfile, approve: approve, onInvitationChanged: onInvitationChanged);

  /// Starts signaling and advertises the host after successful preparation.
  Future<HostSession> _openHost(
    StreamProfile profile, {
    Future<bool> Function(LanPairingRequest)? approve,
    VoidCallback? onInvitationChanged,
  }) async {
    final targetLost = _targetLost?.call();
    await _prepare?.call();
    await _prepareMedia?.call();
    final trust = _trust;
    final host = _LanHostSession(this, _discovery, _releaseDisplay, onInvitationChanged, trust?.deviceId);
    try {
      await backgroundHost?.start();
      final interface = await LanInterfaces.preferred();
      final address = (interface?.address ?? InternetAddress.loopbackIPv4).address;
      host.signaling = await SignalHost.open(
        bindAddress: InternetAddress.anyIPv4,
        advertisedAddress: address,
        wakeTarget: trust != null && approve != null && interface != null ? await wakeTarget(interface.network.name) : null,
        nativeHevc: await _captureMode(),
        pairing: trust == null || approve == null
            ? null
            : (
                deviceId: trust.deviceId,
                deviceName: localName,
                findTrusted: trust.find,
                saveTrusted: (peer) async {
                  await trust.remember(peer);
                  onInvitationChanged?.call();
                },
                approve: approve,
              ),
        onOffer: (offer, requested) => host.acceptOffer(offer, requested ?? profile, null),
        // The wire signature includes the legacy layout, but only the host selects a display.
        onDesktopOffer: (offer, requested, _, size) => host.acceptOffer(offer, requested ?? profile, size),
      );
    } catch (_) {
      await backgroundHost?.stop();
      rethrow;
    }
    try {
      host.watchTarget(targetLost, trust?.revocations);
      host.advertise();
      return host;
    } catch (_) {
      await host.close();
      rethrow;
    }
  }

  @override
  Future<MediaDesktopClientSession> connect(
    PairingInvitation invitation, {
    required void Function() onClosed,
    StreamProfile? profile,
    StreamDesktopSize? desktopSize,
    bool tcpOnly = false,
    bool lanOnly = false,
  }) async {
    await _prepareMedia?.call();
    final desktop = desktopSize ?? _viewerDesktopSize();
    final lanSource = lanOnly ? await _localRouteAddress(invitation.endpoint) : null;
    final requestedEncoding = StreamGeometry.viewerEncoding(profile, desktop);
    final nativeHevc = await _useNativeHevc(invitation, requestedEncoding ?? automaticStreamQuality);
    final encoding = !nativeHevc && requestedEncoding != null && requestedEncoding.fps > 60
        ? (width: requestedEncoding.width, height: requestedEncoding.height, fps: 60)
        : requestedEncoding;
    final directTcp = nativeHevc && (Platform.isWindows || Platform.isLinux) && await _canUseDirectTcp(invitation.endpoint, lanSource);
    final session =
        await DesktopMedia(
          preferHevc: Platform.environment['PUNK_PREFER_HEVC'] == '1',
          preferredVideoCodec: Platform.environment['PUNK_VIDEO_CODEC'],
        ).openClient(
          onClosed: onClosed,
          nativeHevc: nativeHevc,
          directTcpAddress: directTcp ? InternetAddress(invitation.endpoint.host) : null,
          tcpOnly: tcpOnly,
          localLanAddress: lanSource,
          remoteLanAddress: lanOnly ? invitation.endpoint.host : null,
        );
    try {
      Future<String> send(StreamProfile? requested) => SignalClient.sendOffer(
        invitation,
        session.offer,
        profile: requested,
        displayMode: StreamDisplayMode.virtualPrimary,
        desktopSize: desktop,
      );
      late final String answer;
      try {
        answer = await send(encoding);
      } on SignalException catch (error) {
        // Older hosts reject non-preset rates before consuming the invitation.
        // Never retry authentication failures or change the display layout.
        if (error.status != HttpStatus.badRequest || encoding == null || encoding.fps <= 60 || encoding.fps == 90 || encoding.fps == 120) {
          rethrow;
        }
        final fallback = encoding.fps > 120
            ? 120
            : encoding.fps > 90
            ? 90
            : 60;
        answer = await send((width: encoding.width, height: encoding.height, fps: fallback));
      }
      await session.complete(answer);
      await session.waitUntilReady();
      return MediaDesktopClientSession(session, desktop);
    } catch (_) {
      await session.close();
      rethrow;
    }
  }

  /// Checks direct video eligibility on the selected IPv4 route.
  Future<bool> _canUseDirectTcp(Uri endpoint, String? lanSource) async {
    try {
      final source = InternetAddress(lanSource ?? await _localRouteAddress(endpoint)).rawAddress;
      final target = InternetAddress(endpoint.host).rawAddress;
      return source.length == 4 && target.length == 4 && source[0] == target[0] && source[1] == target[1] && source[2] == target[2];
    } on SocketException {
      return false;
    } on FormatException {
      return false;
    }
  }

  /// Resolves the outgoing interface and rejects nonlocal routes.
  Future<String> _localRouteAddress(Uri endpoint) async {
    final InternetAddress? source;
    if (_routeSource case final lookup?) {
      source = InternetAddress.tryParse(await lookup(endpoint) ?? '');
    } else {
      final socket = await Socket.connect(InternetAddress(endpoint.host), endpoint.port, timeout: const Duration(seconds: 5));
      try {
        source = socket.address;
      } finally {
        socket.destroy();
      }
    }
    if (source == null || !await LanInterfaces.isDirectSource(source)) {
      throw const MediaRouteException(
        'No local interface selected. Check the host LAN address '
        'and allow local traffic in the VPN settings.',
      );
    }
    return source.address;
  }

  /// Fits physical display dimensions to the desktop budget.
  StreamDesktopSize? _viewerDesktopSize() {
    final size = _viewerDisplay?.call();
    if (size == null) return null;
    return StreamGeometry.viewerDesktop(width: size.width, height: size.height);
  }

  @override
  Future<MediaDesktopClientSession> connectDiscovered(
    String endpoint, {
    required ViewerOptions options,
    required Future<bool> Function(String code) confirm,
    required VoidCallback onClosed,
  }) async {
    final address = Uri.tryParse('http://$endpoint');
    if (address == null ||
        !address.hasPort ||
        address.path.isNotEmpty ||
        address.userInfo.isNotEmpty ||
        address.hasQuery ||
        address.hasFragment) {
      throw const FormatException('Invalid device address');
    }

    return _connectPaired(address, options, onClosed, confirm, _trustedPeerAt(endpoint));
  }

  @override
  Future<MediaDesktopClientSession> connectInvited(
    PairingInvitation invitation, {
    required ViewerOptions options,
    required VoidCallback onClosed,
    Future<bool> Function(String code)? confirm,
  }) {
    if (confirm == null) return _connectViewer(invitation, options, onClosed, options.desktopSize);
    return _connectPaired(
      invitation.endpoint,
      options,
      onClosed,
      confirm,
      _trustedPeerAt(invitation.endpoint.authority),
      invitation: invitation,
    );
  }

  /// Requires a valid pairing ticket before negotiating media.
  Future<MediaDesktopClientSession> _connectPaired(
    Uri endpoint,
    ViewerOptions options,
    VoidCallback onClosed,
    Future<bool> Function(String code) confirm,
    LanTrustedPeer? trustedPeer, {
    PairingInvitation? invitation,
  }) async {
    final desktop = options.desktopSize ?? _viewerDesktopSize();
    final trust = _trust;
    if (trust == null) throw StateError('Pairing unavailable');
    var cancelled = false;
    unawaited(
      options.cancelPairing?.then((_) {
        cancelled = true;
      }),
    );
    final ticket = await LanPairingClient.request(
      address: endpoint.host,
      port: endpoint.port,
      name: localName,
      deviceId: trust.deviceId,
      confirm: confirm,
      trustedPeer: trustedPeer,
      cancelPairing: options.cancelPairing,
      manualInvitation: invitation,
      saveTrusted: trust.remember,
      saveWake: trust.learnWake,
    );
    if (cancelled) throw const LanPairingException.cancelledByViewer();
    final session = await _connectViewer(ticket, options, onClosed, desktop);
    if (!cancelled) return session;
    await session.close();
    throw const LanPairingException.cancelledByViewer();
  }

  /// Applies the selected transport and desktop settings to an invitation.
  Future<MediaDesktopClientSession> _connectViewer(
    PairingInvitation invitation,
    ViewerOptions options,
    VoidCallback onClosed,
    StreamDesktopSize? desktop,
  ) => connect(
    invitation,
    onClosed: onClosed,
    profile: options.profile,
    desktopSize: desktop,
    tcpOnly: options.tcpOnly,
    lanOnly: options.lanOnly,
  );

  @override
  bool isTrustedDiscovered(String endpoint) => _trustedPeerAt(endpoint) != null;

  @override
  String? platformFor(String address) => _trustedPeerAt(address)?.platform ?? _discovery?.platformFor(address);

  @override
  String? pairedDeviceId(String address) => _trustedPeerAt(address)?.id;

  @override
  List<PairedDevice> offlineDevices(List<DiscoveredPeer> online) =>
      _trust?.offlineDevices({for (final device in online) ?_discovery?.deviceIdFor(device.address)}) ?? const [];

  @override
  Future<void> forgetDevice(String id) async {
    await _trust?.forget(id);
  }

  @override
  Future<bool> wakeDevice(String id, String address) async {
    final trust = _trust;
    final target = WakeOnLan.parse(address);
    if (trust == null || trust.find(id) == null || target == null) return false;
    if (!await LanDiscovery.wake(target)) return false;
    await trust.rememberWake(id, target);
    return true;
  }

  /// Looks up saved trust by advertised identity at this endpoint.
  LanTrustedPeer? _trustedPeerAt(String endpoint) {
    final id = _discovery?.deviceIdFor(endpoint);
    return id == null ? null : _trust?.find(id);
  }

  @override
  Future<void> close() async => _discovery?.close();
}

/// Adapts a media connection to a remote desktop with normalized input.
final class MediaDesktopClientSession implements StreamingSession {
  MediaDesktopClientSession(this._media, [this.requestedDesktopSize]);

  /// Media resources owned until disconnection.
  final MediaClientSession _media;

  @override
  final StreamDesktopSize? requestedDesktopSize;

  @override
  StreamDesktopSize? get actualDesktopSize => _media.actualDesktopSize;

  @override
  ValueListenable<double?> get aspectRatioChanges => _media.aspectRatioChanges;

  @override
  ValueListenable<StreamDiagnostics?> get streamDiagnostics => _media.streamDiagnostics;

  @override
  void setClipboardSyncEnabled(bool enabled) => _media.setClipboardSyncEnabled(enabled);

  @override
  Future<StreamProfile> updateStreamProfile(StreamProfile profile) => _media.updateStreamProfile(profile);

  @override
  StreamProfile? get fixedStreamProfile => _media.nativeProfile;

  @override
  StreamProfile encodingProfile(StreamProfile? quality) {
    if (fixedStreamProfile case final profile?) return profile;
    final target = StreamGeometry.viewerEncoding(quality, requestedDesktopSize) ?? automaticStreamQuality;
    return target.fps <= 60 ? target : (width: target.width, height: target.height, fps: 60);
  }

  @override
  Widget buildSurface() => _media.buildSurface();

  @override
  void sendInput(RemoteInput input) => _media.sendInput(input.encode());

  @override
  Future<void> close() => _media.close();
}
