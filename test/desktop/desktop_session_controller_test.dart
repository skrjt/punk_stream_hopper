import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/desktop/desktop_client_session.dart';
import 'package:punk_stream_hopper/desktop/desktop_controller.dart';
import 'package:punk_stream_hopper/desktop/desktop_session_controller.dart';
import 'package:punk_stream_hopper/desktop/paired_device.dart';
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

class _ApprovalHost extends _Platform implements DiscoverableHost, HostSession {
  late Future<bool> Function(PairingRequest) requestApproval;

  @override
  PairingInvitation get invitation => PairingInvitation.create(address: '127.0.0.1', port: 44112);

  @override
  Future<HostSession> startDiscoverableHosting({
    required Future<bool> Function(PairingRequest) approve,
    required VoidCallback onInvitationChanged,
  }) async {
    requestApproval = approve;
    return this;
  }
}

class _LegacyLanPeer extends _Platform implements PairingGateway {
  bool requestedPairing = false;

  bool attemptedDirectConnection = false;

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
    bool tcpOnly = false,
    bool lanOnly = false,
  }) async {
    attemptedDirectConnection = true;
    throw StateError('Direct connection forbidden');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SleepingHost extends _LegacyLanPeer implements PairedDeviceGateway {
  static const mac = (id: 'studio', name: 'Mac', platform: 'macos', wakeAddress: '02:11:22:33:44:55');
  static const current = '192.168.1.25:49000';
  final packets = <String>[];
  final connections = <String>[];
  StreamDesktopSize? requestedSize;
  StreamProfile? requestedProfile;
  Completer<_Client>? firstAttempt;
  Completer<bool>? sending;

  @override
  String? pairedDeviceId(String address) => address == current ? mac.id : 'other';

  @override
  List<PairedDevice> offlineDevices(List<DiscoveredPeer> online) =>
      online.any((peer) => pairedDeviceId(peer.address) == mac.id) ? [] : [mac];

  @override
  Future<bool> wakeDevice(String id, String address) async {
    packets.add(address);
    return sending?.future ?? true;
  }

  @override
  Future<_Client> connectDiscovered(
    String endpoint, {
    required ViewerOptions options,
    required Future<bool> Function(String) confirm,
    required VoidCallback onClosed,
  }) async {
    connections.add(endpoint);
    requestedSize = options.desktopSize;
    requestedProfile = options.profile;
    if (connections.length == 1 && firstAttempt != null) return firstAttempt!.future;
    return _Client();
  }
}

void main() {
  test('No decision within 45 seconds clears the prompt and reports expiry instead of denial', () async {
    final host = _ApprovalHost();
    final receiver = DesktopSessionController(platform: host, fullscreen: (_) async {});
    await receiver.startHosting();
    final ended = Completer<void>();
    final request = runZoned(
      () => host.requestApproval((name: 'Guest', address: '192.168.1.25', platform: 'linux', ended: ended.future)),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, delay, callback) {
          expect(delay, const Duration(seconds: 45));
          return parent.createTimer(zone, Duration.zero, callback);
        },
      ),
    );
    expect(receiver.pairingRequest, isNotNull);
    await expectLater(request, throwsA(isA<TimeoutException>()));
    ended.complete();
    expect(receiver.pairingRequest, isNull);
    await receiver.shutdown();
    receiver.dispose();
  });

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

    group('Connecting to an offline computer', () {
      late _SleepingHost sleeping;
      late DesktopSessionController client;
      const mac = _SleepingHost.mac;
      const size = (width: 1920, height: 1080);

      setUp(() {
        sleeping = _SleepingHost();
        client = DesktopSessionController(platform: sleeping, fullscreen: (_) async {});
      });

      tearDown(() async {
        await client.shutdown();
        client.dispose();
      });

      test('Auto uses the real monitor rate and explicit limits remain independent', () async {
        await client.connectDiscovered(_SleepingHost.current, desktopSize: size, monitorFps: 165, confirm: (_) async => false);
        expect(sleeping.requestedProfile, (width: 1920, height: 1080, fps: 165));
        await client.disconnect();
        const limit = (width: 1280, height: 720, fps: 30);
        await client.connectDiscovered(
          _SleepingHost.current,
          desktopSize: size,
          monitorFps: 165,
          profile: limit,
          confirm: (_) async => false,
        );
        expect(sleeping.requestedProfile, limit);
      });

      testWidgets('One click waits for the same identity and connects using the new endpoint', (tester) async {
        final connecting = client.connectSavedDevice(mac.id, mac.wakeAddress, size, monitorFps: 75);
        await tester.pump();
        expect(sleeping.packets, [mac.wakeAddress]);
        expect(client.isWaking(mac.id), isTrue);
        sleeping.deviceEvents.add([(name: mac.name, address: '192.168.1.4:49100')]);
        await tester.pump();
        expect(sleeping.connections, isEmpty);
        sleeping.deviceEvents.add([(name: 'Renamed', address: _SleepingHost.current)]);
        await tester.pump();
        await connecting;
        expect(sleeping.connections, [_SleepingHost.current]);
        expect(sleeping.requestedSize, size);
        expect(sleeping.requestedProfile?.fps, 75);
        expect(client.isConnected, isTrue);
        expect(client.offlineDevices, isEmpty);
        expect(client.isWaking(mac.id), isFalse);
      });

      testWidgets('A host that drops offline during connection wakes and reconnects once', (tester) async {
        sleeping.firstAttempt = Completer<_Client>();
        sleeping.deviceEvents.add([(name: mac.name, address: _SleepingHost.current)]);
        await tester.pump();
        final connecting = client.connectDiscovered(_SleepingHost.current, desktopSize: size, confirm: (_) async => false);
        await tester.pump();
        expect(sleeping.packets, isEmpty);
        sleeping.deviceEvents.add([]);
        await tester.pump();
        sleeping.firstAttempt!.completeError(TimeoutException('host went to sleep'));
        await tester.pump();
        expect(sleeping.packets, [mac.wakeAddress]);
        sleeping.deviceEvents.add([(name: mac.name, address: _SleepingHost.current)]);
        await tester.pump();
        await connecting;
        expect(sleeping.connections, [_SleepingHost.current, _SleepingHost.current]);
        expect(client.isConnected, isTrue);
      });

      testWidgets('A failed wake send ends the attempt without waiting for a heartbeat', (tester) async {
        sleeping.sending = Completer<bool>()..complete(false);
        final connecting = client.connectSavedDevice(mac.id, mac.wakeAddress, size);
        await tester.pump();
        await connecting;
        expect(client.statusMessage?.error, WakeFailure.network);
        expect(client.isConnecting, isFalse);
      });

      for (final cancel in [true, false]) {
        testWidgets('Late announcements after ${cancel ? 'cancel' : 'timeout'} never start a connection', (tester) async {
          if (cancel) sleeping.sending = Completer<bool>();
          final connecting = client.connectSavedDevice(mac.id, mac.wakeAddress, size);
          await tester.pump();
          if (cancel) client.cancelWake();
          await tester.pump(cancel ? Duration.zero : const Duration(seconds: 21));
          await connecting;
          sleeping.sending?.complete(true);
          expect(client.statusMessage?.error, cancel ? isNull : WakeFailure.timeout);
          expect(client.isWaking(mac.id), isFalse);
          sleeping.deviceEvents.add([(name: mac.name, address: _SleepingHost.current)]);
          await tester.pump();
          expect(sleeping.connections, isEmpty);
          expect(client.isConnecting, isFalse);
        });
      }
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

      await client.connect(invitation, tcpOnly: true, lanOnly: true, confirm: (_) async => true);

      expect(legacy.requestedPairing, isTrue);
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
