import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:punk_windows/punk_windows.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';
import 'package:synchronized/synchronized.dart';

import '../media/desktop_media.dart';
import 'desktop_client_session.dart';
import 'install_trust_store.dart';
import 'stream_diagnostics.dart';

/// Общий жизненный цикл LAN-сеанса для платформ с захватом рабочего стола.
abstract class LanDesktopPlatform<T extends MediaDesktopClientSession>
    implements RemoteDesktopPlatform<T>, HostGateway {
  LanDesktopPlatform({
    required this._discovery,
    this._trust,
    this._viewerDisplay,
  });

  final LanDiscovery? _discovery;
  final InstallTrustStore? _trust;
  final Size? Function()? _viewerDisplay;

  @override
  String get localName => Platform.localHostname;

  @override
  Stream<List<DiscoveredPeer>> get devices =>
      _discovery?.devices ?? const Stream.empty();

  @override
  HostGateway get host => this;

  /// Выбирает источник захвата и привязывает ввод к той же геометрии.
  Future<ScreenCaptureSource> pinInputTarget(
    StreamDesktopSize size,
    StreamDisplayMode displayMode, {
    required int refreshRate,
  });

  Future<void> applyInput(RemoteInput input);

  /// Освобождает ввод и сбрасывает привязку к экрану, в том числе после ошибки.
  Future<void> clearInputTarget();

  T createClient(MediaClientSession session, StreamDesktopSize? desktopSize);

  @override
  Future<HostSession> startHosting(StreamProfile profile) => openHost(profile);

  Future<HostSession> startDiscoverableHosting({
    required Future<bool> Function(LanPairingRequest) approve,
    required VoidCallback onInvitationChanged,
  }) => openHost(
    automaticStreamProfile,
    approve: approve,
    onInvitationChanged: onInvitationChanged,
  );

  @protected
  Future<HostSession> openHost(
    StreamProfile profile, {
    Future<void> Function()? prepare,
    Future<void> Function()? releaseDisplay,
    Stream<void>? targetLost,
    Future<bool> Function(LanPairingRequest)? approve,
    VoidCallback? onInvitationChanged,
  }) async {
    await prepare?.call();
    final trust = _trust;
    final host = _LanHostSession(
      this,
      _discovery,
      releaseDisplay,
      onInvitationChanged,
      trust?.deviceId,
    );
    try {
      final interface = await preferredLanInterface();
      final address =
          (interface?.address ?? InternetAddress.loopbackIPv4).address;
      Future<String> accept(
        String offer,
        StreamProfile? requested, [
        StreamDisplayMode? mode,
        StreamDesktopSize? desktopSize,
      ]) => host.acceptOffer(
        offer,
        requested ?? profile,
        mode ?? StreamDisplayMode.primary,
        desktopSize,
      );
      host.signaling = await SignalHost.open(
        bindAddress: InternetAddress.anyIPv4,
        advertisedAddress: address,
        nativeHevc: Platform.isMacOS,
        pairing: trust == null || approve == null
            ? null
            : (
                deviceId: trust.deviceId,
                deviceName: localName,
                findTrusted: trust.find,
                saveTrusted: trust.remember,
                approve: approve,
              ),
        onOffer: accept,
        onDisplayOffer: accept,
        onDesktopOffer: accept,
      );
    } catch (_) {
      await releaseDisplay?.call();
      rethrow;
    }
    host.watchTarget(targetLost);
    host.advertise();
    return host;
  }

  @override
  Future<T> connect(
    PairingInvitation invitation, {
    required void Function() onClosed,
    StreamProfile? profile,
    StreamDesktopSize? desktopSize,
    StreamDisplayMode? displayMode,
    bool tcpOnly = false,
    bool lanOnly = false,
  }) async {
    final desktop = desktopSize ?? _viewerDesktopSize();
    final lanSource = lanOnly
        ? await _localRouteAddress(invitation.endpoint)
        : null;
    final requestedEncoding = _viewerEncoding(profile, desktop);
    final nativeHevc =
        Platform.isWindows &&
        await supportsNativeHevc(invitation) &&
        await _canDecodeNativeHevc(requestedEncoding ?? automaticStreamQuality);
    final encoding =
        !nativeHevc && requestedEncoding != null && requestedEncoding.fps > 60
        ? (
            width: requestedEncoding.width,
            height: requestedEncoding.height,
            fps: 60,
          )
        : requestedEncoding;
    final directTcp =
        nativeHevc && await _canUseDirectTcp(invitation.endpoint, lanSource);
    final session =
        await DesktopMedia(
          preferHevc: Platform.environment['PUNK_PREFER_HEVC'] == '1',
          preferredVideoCodec: Platform.environment['PUNK_VIDEO_CODEC'],
        ).openClient(
          onClosed: onClosed,
          nativeHevc: nativeHevc,
          directTcpAddress: directTcp
              ? InternetAddress(invitation.endpoint.host)
              : null,
          tcpOnly: tcpOnly,
          localLanAddress: lanSource,
          remoteLanAddress: lanOnly ? invitation.endpoint.host : null,
        );
    try {
      final answer = await signalOffer(
        invitation,
        session.offer,
        profile: encoding,
        displayMode: displayMode,
        desktopSize: desktop,
      );
      await session.complete(answer);
      await session.waitUntilReady();
      return createClient(session, desktop);
    } catch (_) {
      await session.close();
      rethrow;
    }
  }

  Future<bool> _canDecodeNativeHevc(StreamProfile encoding) async {
    const windows = WindowsDesktopControls();
    try {
      final texture = await windows.createNativeHevcDecoder(
        width: encoding.width,
        height: encoding.height,
        fps: encoding.fps,
      );
      await windows.closeNativeHevcDecoder(texture);
      return true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> _canUseDirectTcp(Uri endpoint, String? lanSource) async {
    try {
      final source = InternetAddress(
        lanSource ?? await _localRouteAddress(endpoint),
      ).rawAddress;
      final target = InternetAddress(endpoint.host).rawAddress;
      return source[0] == target[0] &&
          source[1] == target[1] &&
          source[2] == target[2];
    } on SocketException {
      return false;
    } on FormatException {
      return false;
    }
  }

  Future<String> _localRouteAddress(Uri endpoint) async {
    final socket = await Socket.connect(
      InternetAddress(endpoint.host),
      endpoint.port,
      timeout: const Duration(seconds: 5),
    );
    final InternetAddress source;
    try {
      source = socket.address;
    } finally {
      socket.destroy();
    }
    if (!await isDirectLanSource(source)) {
      throw const FormatException(
        'Система не выбрала локальный интерфейс. Проверьте LAN-адрес хоста '
        'и разрешите доступ к локальной сети в настройках VPN.',
      );
    }
    return source.address;
  }

  StreamDesktopSize? _viewerDesktopSize() {
    final size = _viewerDisplay?.call();
    if (size == null) return null;
    final desktop = viewerStreamProfile(width: size.width, height: size.height);
    return (width: desktop.width, height: desktop.height);
  }

  Future<T> connectDiscovered(
    String endpoint, {
    StreamProfile? profile,
    StreamDesktopSize? desktopSize,
    StreamDisplayMode? displayMode,
    bool tcpOnly = false,
    bool lanOnly = false,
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
      throw const FormatException('Некорректный адрес устройства');
    }
    return _connectPaired(
      address: address.host,
      port: address.port,
      confirm: confirm,
      trustedPeer: _trustedPeerAt(endpoint),
      onClosed: onClosed,
      profile: profile,
      desktopSize: desktopSize ?? _viewerDesktopSize(),
      displayMode: displayMode,
      tcpOnly: tcpOnly,
      lanOnly: lanOnly,
    );
  }

  Future<T> connectInvited(
    PairingInvitation invitation, {
    required Future<bool> Function(String code) confirm,
    required VoidCallback onClosed,
    StreamProfile? profile,
    StreamDesktopSize? desktopSize,
    StreamDisplayMode? displayMode,
    bool tcpOnly = false,
    bool lanOnly = false,
  }) => _connectPaired(
    address: invitation.endpoint.host,
    port: invitation.endpoint.port,
    confirm: confirm,
    trustedPeer: _trustedPeerAt(invitation.endpoint.authority),
    manualInvitation: invitation,
    onClosed: onClosed,
    profile: profile,
    desktopSize: desktopSize ?? _viewerDesktopSize(),
    displayMode: displayMode,
    tcpOnly: tcpOnly,
    lanOnly: lanOnly,
  );

  Future<T> _connectPaired({
    required String address,
    required int port,
    required Future<bool> Function(String code) confirm,
    required LanTrustedPeer? trustedPeer,
    PairingInvitation? manualInvitation,
    required VoidCallback onClosed,
    StreamProfile? profile,
    required StreamDesktopSize? desktopSize,
    StreamDisplayMode? displayMode,
    required bool tcpOnly,
    required bool lanOnly,
  }) async {
    final trust = _trust;
    if (trust == null) throw StateError('Сопряжение недоступно');
    final ticket = await requestLanPairing(
      address: address,
      port: port,
      name: localName,
      deviceId: trust.deviceId,
      confirm: confirm,
      trustedPeer: trustedPeer,
      manualInvitation: manualInvitation,
      saveTrusted: trust.remember,
    );
    return connect(
      ticket,
      onClosed: onClosed,
      profile: profile,
      desktopSize: desktopSize,
      displayMode: displayMode,
      tcpOnly: tcpOnly,
      lanOnly: lanOnly,
    );
  }

  bool isTrustedDiscovered(String endpoint) => _trustedPeerAt(endpoint) != null;

  String? get trustStorageMessage => _trust?.isPersistent == false
      ? 'Защищённое хранилище недоступно. Доверие сохранится до выхода.'
      : null;

  LanTrustedPeer? _trustedPeerAt(String endpoint) {
    final id = _discovery?.deviceIdFor(endpoint);
    return id == null ? null : _trust?.find(id);
  }

  @override
  Future<void> close() async => _discovery?.close();
}

StreamProfile? _viewerEncoding(
  StreamProfile? quality,
  StreamDesktopSize? desktop,
) {
  if (desktop == null) return quality;
  if (quality == null) {
    return (width: desktop.width, height: desktop.height, fps: 60);
  }
  return encodingProfileForDesktop(quality, desktop);
}

/// Просмотр рабочего стола и доступ к нативной поверхности видеодорожки.
class MediaDesktopClientSession implements DesktopClientSession {
  MediaDesktopClientSession(this.media, [this.requestedDesktopSize]);

  final MediaClientSession media;
  final StreamDesktopSize? requestedDesktopSize;
  StreamDesktopSize? get actualDesktopSize => media.actualDesktopSize;

  @override
  ValueListenable<double?> get aspectRatioChanges => media.aspectRatioChanges;

  ValueListenable<StreamDiagnostics?> get streamDiagnostics =>
      media.streamDiagnostics;

  Future<StreamProfile> updateStreamProfile(StreamProfile profile) =>
      media.updateStreamProfile(profile);

  StreamProfile encodingProfile(StreamProfile? quality) =>
      _viewerEncoding(quality, requestedDesktopSize) ?? automaticStreamQuality;

  @override
  Widget buildSurface() => media.buildSurface();

  @override
  void sendInput(RemoteInput input) => media.sendInput(input.encode());

  @override
  Future<void> close() => media.close();
}

final class _LanHostSession implements HostSession {
  _LanHostSession(
    this._platform,
    this._discovery,
    this._releaseDisplay,
    this._onInvitationChanged,
    this._deviceId,
  );

  final LanDesktopPlatform<MediaDesktopClientSession> _platform;
  final LanDiscovery? _discovery;
  final Future<void> Function()? _releaseDisplay;
  final VoidCallback? _onInvitationChanged;
  final String? _deviceId;
  final _lifecycle = Lock();
  final _inputQueue = Lock();

  late final SignalHost signaling;
  StreamSubscription<void>? _targetChanges;
  MediaHostSession? _active;
  Future<void>? _closing;
  bool _acceptInput = false;

  @override
  PairingInvitation get invitation => signaling.invitation;

  void advertise() => _discovery?.advertise(
    name: _platform.localName,
    address: invitation.endpoint.host,
    port: invitation.endpoint.port,
    deviceId: _deviceId,
  );

  @override
  Future<void> close() => _closing ??= _close();

  void watchTarget(Stream<void>? events) {
    _targetChanges = events?.listen(
      (_) => _connectionLost(),
      onError: (Object error, StackTrace stack) => _connectionLost(),
    );
  }

  Future<void> _close() async {
    _acceptInput = false;
    _discovery?.stopAdvertising();
    try {
      await Future.wait([
        signaling.close(),
        if (_targetChanges case final changes?) changes.cancel(),
      ]);
    } finally {
      await _lifecycle.synchronized(_closePeer);
    }
  }

  Future<String> acceptOffer(
    String offer,
    StreamProfile profile,
    StreamDisplayMode displayMode,
    StreamDesktopSize? desktopSize,
  ) => _lifecycle.synchronized(() async {
    if (_closing != null) throw StateError('Трансляция завершена');
    try {
      final display = await _platform.pinInputTarget(
        desktopSize ?? (width: profile.width, height: profile.height),
        displayMode,
        refreshRate: profile.fps > 60 ? profile.fps : 60,
      );
      final session = await DesktopMedia(screen: display).accept(
        offer,
        width: profile.width,
        height: profile.height,
        fps: profile.fps,
        directTcpAddress: Platform.isMacOS
            ? InternetAddress(invitation.endpoint.host)
            : null,
        onInput: _onInput,
        onClosed: _connectionLost,
      );
      if (_closing != null) {
        await session.close();
        throw StateError('Трансляция завершена');
      }
      _active = session;
      _acceptInput = true;
      return session.answer;
    } catch (_) {
      try {
        await _platform.clearInputTarget();
      } finally {
        await _releaseDisplay?.call();
      }
      rethrow;
    }
  });

  void _connectionLost() {
    _acceptInput = false;
    _observe(_lifecycle.synchronized(_closePeer));
  }

  Future<void> _closePeer() async {
    _acceptInput = false;
    final session = _active;
    _active = null;
    if (session == null) return;
    try {
      await _inputQueue.synchronized(_platform.clearInputTarget);
    } finally {
      try {
        await session.close();
      } finally {
        await _releaseDisplay?.call();
      }
    }
    if (_closing == null && signaling.rearm()) {
      advertise();
      _onInvitationChanged?.call();
    }
  }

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

  void _observe(Future<void> operation) {
    unawaited(
      operation.catchError((Object error, StackTrace stackTrace) {
        stderr.writeln(
          'Операция удалённого ввода завершилась ошибкой (${error.runtimeType})\n$stackTrace',
        );
      }),
    );
  }
}
