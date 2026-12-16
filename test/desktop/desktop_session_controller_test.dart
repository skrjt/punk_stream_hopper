import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/desktop/desktop_client_session.dart';
import 'package:punk_stream_hopper/desktop/desktop_controller.dart';
import 'package:punk_stream_hopper/desktop/desktop_session_controller.dart';
import 'package:punk_stream_hopper/desktop/pairing_gateway.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';

class _Client implements DesktopClientSession {
  final inputs = <String>[];
  final aspect = ValueNotifier<double?>(null);
  var closed = false;

  @override
  ValueListenable<double?> get aspectRatioChanges => aspect;

  @override
  Widget buildSurface() => const SizedBox();

  @override
  Future<void> close() async => closed = true;

  @override
  void sendInput(RemoteInput input) => inputs.add(input.encode());
}

class _Platform implements RemoteDesktopPlatform<_Client>, HostGateway {
  bool hostAvailable = true;
  late VoidCallback remoteClose;
  final entered = Completer<void>();
  var connection = Completer<_Client>();
  final deviceEvents = StreamController<List<DiscoveredPeer>>();

  @override
  String get localName => 'Office';

  @override
  Stream<List<DiscoveredPeer>> get devices => deviceEvents.stream;

  @override
  HostGateway? get host => hostAvailable ? this : null;

  @override
  Future<_Client> connect(PairingInvitation invitation, {required void Function() onClosed, StreamProfile? profile}) {
    remoteClose = onClosed;
    if (!entered.isCompleted) entered.complete();
    return connection.future;
  }

  @override
  Future<HostSession> startHosting(StreamProfile profile) async => throw StateError('Capture unavailable');

  @override
  Future<void> close() => deviceEvents.close();
}

class _LegacyLanPeer extends _Platform implements PairingGateway {
  bool requestedPairing = false;

  bool attemptedDirectConnection = false;

  StreamDisplayMode? requestedDisplayMode;

  bool requestedTcpOnly = false;

  bool requestedLanOnly = false;

  @override
  bool get hasTemporaryTrust => false;

  @override
  Future<_Client> connectInvited(
    PairingInvitation invitation, {
    Future<bool> Function(String code)? confirm,
    required VoidCallback onClosed,
    required ViewerOptions options,
  }) async {
    requestedPairing = confirm != null;
    requestedDisplayMode = options.displayMode;
    requestedTcpOnly = options.tcpOnly;
    requestedLanOnly = options.lanOnly;
    throw const LanPairingException(HttpStatus.notFound);
  }

  @override
  Future<_Client> connect(
    PairingInvitation invitation, {
    required VoidCallback onClosed,
    StreamProfile? profile,
    StreamDesktopSize? desktopSize,
    StreamDisplayMode? displayMode,
    bool tcpOnly = false,
    bool lanOnly = false,
  }) async {
    attemptedDirectConnection = true;
    throw StateError('Direct connection forbidden');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('$DesktopSessionController', () {
    final invitation = PairingInvitation.create(address: '127.0.0.1', port: 41000).code;
    late _Platform platform;
    late DesktopSessionController controller;

    setUp(() {
      platform = _Platform();
      controller = DesktopSessionController(platform: platform, fullscreen: (_) async {});
    });

    tearDown(() async {
      await controller.shutdown();
      controller.dispose();
    });

    test('Rejects invalid invitations before calling the platform', () async {
      await controller.connect('error');

      expect(platform.entered.isCompleted, isFalse);
      expect(controller.statusMessage, isNotNull);
    });

    test('Skips platforms that do not support TCP', () async {
      await controller.connect(invitation, tcpOnly: true);

      expect(platform.entered.isCompleted, isFalse);
      expect(controller.statusMessage?.error, isA<UnsupportedError>());
    });

    test('Cancelling locally clears the pending session without hiding host denials', () async {
      final first = controller.connect(invitation);
      await platform.entered.future;
      platform.connection.completeError(const LanPairingException.cancelledByViewer());
      await first;
      expect(controller.isConnecting, isFalse);
      expect(controller.statusMessage, isNull);

      platform.connection = Completer<_Client>();
      final retry = controller.connect(invitation);
      await Future<void>.delayed(Duration.zero);
      const denied = LanPairingException(HttpStatus.forbidden);
      platform.connection.completeError(denied);
      await retry;
      expect(controller.statusMessage?.error, denied);
    });

    test('Requests a host update after an invitation returns 404', () async {
      final legacy = _LegacyLanPeer();
      final client = DesktopSessionController(platform: legacy, fullscreen: (_) async {});
      addTearDown(() async {
        await client.shutdown();
        client.dispose();
      });

      await client.connect(invitation, displayMode: StreamDisplayMode.extended, tcpOnly: true, lanOnly: true, confirm: (_) async => true);

      expect(legacy.requestedPairing, isTrue);
      expect(legacy.requestedDisplayMode, StreamDisplayMode.extended);
      expect(legacy.requestedTcpOnly, isTrue);
      expect(legacy.requestedLanOnly, isTrue);
      expect(legacy.attemptedDirectConnection, isFalse);
      expect(client.isConnected, isFalse);
      expect(client.statusMessage?.error, isA<LanPairingException>().having((error) => error.status, 'status', HttpStatus.notFound));
    });

    test('Exposes the remote display and forwards input after connecting', () async {
      final session = _Client();
      platform.connection.complete(session);

      await controller.connect(invitation);
      controller.pointerMove(0.25, 0.8);

      expect(controller.isConnected, isTrue);
      expect(session.inputs, ['[0,0.25,0.8]']);
    });

    test('Disconnecting during setup closes a late session', () async {
      final session = _Client();
      final connecting = controller.connect(invitation);
      await Future.any([platform.entered.future, connecting]);

      final disconnecting = controller.disconnect();
      platform.connection.complete(session);
      await Future.wait([connecting, disconnecting]);

      expect(controller.isConnected, isFalse);
      expect(session.closed, isTrue);
      expect(session.inputs, ['[4]']);
    });

    test('A late closure from the previous session leaves the current one active', () async {
      final first = _Client();
      platform.connection.complete(first);
      await controller.connect(invitation);
      final closeFirst = platform.remoteClose;
      await controller.disconnect();

      final second = _Client();
      platform.connection = Completer<_Client>()..complete(second);
      await controller.connect(invitation);
      closeFirst();
      await controller.setFullscreen(true);

      expect(first.closed, isTrue);
      expect(controller.isConnected, isTrue);
      expect(controller.isFullscreen, isTrue);
      expect(second.closed, isFalse);
    });

    test('Shutdown during setup closes a late session', () async {
      final session = _Client();
      final connecting = controller.connect(invitation);
      await platform.entered.future;
      final shutdown = controller.shutdown();
      platform.connection.complete(session);
      await Future.wait([connecting, shutdown]);

      expect(controller.isConnected, isFalse);
      expect(session.closed, isTrue);
      expect(session.inputs, isEmpty);
    });

    test('Reports host startup failure and allows retry', () async {
      await controller.startHosting();

      expect(controller.hostInvitation, isNull);
      expect(controller.statusMessage, isNotNull);
    });

    test('Viewer-only platforms can connect with hosting disabled', () async {
      platform.hostAvailable = false;

      await controller.startHosting();

      expect(controller.hostInvitation, isNull);
      expect(controller.statusMessage?.event, DesktopEvent.viewerOnly);
    });
  });
}
