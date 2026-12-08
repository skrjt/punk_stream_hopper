import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:punk_windows/punk_windows.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';
import 'package:synchronized/synchronized.dart';

import '../media/desktop_media.dart';
import 'desktop_client_session.dart';

/// Реализация сеансов и локального обнаружения на Windows
final class WindowsRemoteDesktopPlatform
    implements RemoteDesktopPlatform<WindowsClientSession>, HostGateway {
  WindowsRemoteDesktopPlatform({
    required this._controls,
    required this._discovery,
  });

  final WindowsDesktopControls _controls;
  final LanDiscovery? _discovery;
  final _media = const DesktopMedia();

  @override
  String get localName => Platform.localHostname;

  @override
  Stream<List<DiscoveredPeer>> get devices =>
      _discovery?.devices ?? const Stream.empty();

  @override
  HostGateway get host => this;

  @override
  Future<HostSession> startHosting(StreamProfile profile) async {
    final address = await _localAddress();
    final host = await _WindowsHostSession.open(
      controls: _controls,
      profile: profile,
      address: address,
      onAccepted: () => _discovery?.stopAdvertising(),
    );
    _discovery?.advertise(
      name: localName,
      address: address,
      port: host.invitation.endpoint.port,
    );
    return _AdvertisedHost(host, _discovery);
  }

  @override
  Future<WindowsClientSession> connect(
    PairingInvitation invitation, {
    required void Function() onClosed,
  }) async {
    final session = await _media.openClient(onClosed: onClosed);
    try {
      final answer = await signalOffer(invitation, session.offer);
      await session.complete(answer);
      await session.waitUntilReady();
      return WindowsClientSession(session);
    } catch (_) {
      await session.close();
      rethrow;
    }
  }

  @override
  Future<void> close() async => _discovery?.close();

  Future<String> _localAddress() async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLinkLocal: true,
    );
    final candidates = [
      for (final interface in interfaces)
        for (final address in interface.addresses)
          if (_isAddressSupported(address.address))
            (address: address, interface: interface.name),
    ];
    candidates.sort(
      (left, right) =>
          _addressPriority(left).compareTo(_addressPriority(right)),
    );
    return candidates.firstOrNull?.address.address ??
        InternetAddress.loopbackIPv4.address;
  }

  bool _isAddressSupported(String address) =>
      address.startsWith('192.168.') ||
      address.startsWith('10.') ||
      address.startsWith('169.254.') ||
      RegExp(r'^172\.(1[6-9]|2[0-9]|3[01])\.').hasMatch(address);

  int _addressPriority(({InternetAddress address, String interface}) value) {
    if (value.address.isLinkLocal) return 2;
    if (RegExp(
      'vpn|virtual|vethernet|wsl|docker|tunnel',
      caseSensitive: false,
    ).hasMatch(value.interface)) {
      return 1;
    }
    return 0;
  }
}

/// Просмотр рабочего стола и доступ к нативной поверхности видеодорожки
final class WindowsClientSession implements DesktopClientSession {
  WindowsClientSession(this.media);

  /// Медиаресурс для Flutter-представления
  final MediaClientSession media;

  @override
  ValueListenable<double?> get aspectRatioChanges => media.aspectRatioChanges;

  @override
  Widget buildSurface() => media.buildSurface();

  @override
  void sendInput(RemoteInput input) => media.sendInput(input.encode());

  @override
  Future<void> close() => media.close();
}

final class _AdvertisedHost implements HostSession {
  _AdvertisedHost(this._session, this._discovery);

  final _WindowsHostSession _session;
  final LanDiscovery? _discovery;

  @override
  PairingInvitation get invitation => _session.invitation;

  @override
  Future<void> close() {
    _discovery?.stopAdvertising();
    return _session.close();
  }
}

final class _WindowsHostSession implements HostSession {
  _WindowsHostSession(this._controls);

  final WindowsDesktopControls _controls;
  final _lifecycle = Lock();
  final _inputQueue = Lock();

  late final SignalHost _signaling;
  MediaHostSession? _active;
  bool _closed = false;
  bool _acceptInput = false;

  static Future<_WindowsHostSession> open({
    required WindowsDesktopControls controls,
    required StreamProfile profile,
    required String address,
    required void Function() onAccepted,
  }) async {
    final host = _WindowsHostSession(controls);
    host._signaling = await SignalHost.open(
      bindAddress: InternetAddress.anyIPv4,
      advertisedAddress: address,
      onOffer: (offer) async {
        final answer = await host._acceptOffer(offer, profile);
        onAccepted();
        return answer;
      },
    );
    return host;
  }

  @override
  PairingInvitation get invitation => _signaling.invitation;

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _acceptInput = false;
    try {
      await _signaling.close();
    } finally {
      await _lifecycle.synchronized(_closePeer);
    }
  }

  Future<String> _acceptOffer(String offer, StreamProfile profile) =>
      _lifecycle.synchronized(() async {
        if (_closed) throw StateError('Трансляция завершена');
        final display = await _controls.primaryDisplay();
        await _controls.pinInputTarget(
          deviceName: display.deviceName,
          sourceIndex: display.sourceIndex,
          width: display.width,
          height: display.height,
        );
        try {
          final capture = DesktopMedia(primaryDisplay: () async => display);
          final session = await capture.accept(
            offer,
            width: profile.width,
            height: profile.height,
            fps: profile.fps,
            onInput: _onInput,
            onClosed: () => _observe(_lifecycle.synchronized(_closePeer)),
          );
          if (_closed) {
            await session.close();
            throw StateError('Трансляция завершена');
          }
          _active = session;
          _acceptInput = true;
          return session.answer;
        } catch (_) {
          await _controls.clearInputTarget();
          rethrow;
        }
      });

  Future<void> _closePeer() async {
    _acceptInput = false;
    final session = _active;
    _active = null;
    if (session == null) return;
    try {
      await _inputQueue.synchronized(() async {
        try {
          await _controls.releaseAll();
        } finally {
          await _controls.clearInputTarget();
        }
      });
    } finally {
      await session.close();
    }
  }

  void _onInput(String payload) {
    final input = RemoteInput.decode(payload);
    if (!_acceptInput || input == null) return;
    _observe(
      _inputQueue.synchronized(() async {
        if (!_acceptInput) return;
        try {
          await switch (input) {
            MovePointer(:final x, :final y) => _controls.move(x, y),
            PointerButton(:final button, :final pressed, :final x, :final y) =>
              _controls.button(button, pressed, x, y),
            ScrollInput(:final dx, :final dy) => _controls.scroll(dx, dy),
            KeyboardInput(:final usage, :final pressed) => _controls.key(
              usage,
              pressed,
            ),
            ReleaseInput() => _controls.releaseAll(),
          };
        } catch (_) {
          _acceptInput = false;
          _observe(_lifecycle.synchronized(_closePeer));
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
