import 'dart:async';
import 'dart:io' show HttpStatus;
import 'dart:ui' show KeyData, KeyEventType;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:punk_stream_hopper/desktop/desktop_controller.dart';
import 'package:punk_stream_hopper/desktop/paired_device.dart';
import 'package:punk_stream_hopper/l10n/generated/app_localizations.dart';
import 'package:punk_stream_hopper/platform/windows_desktop_controls.dart';
import 'package:punk_stream_hopper/workspace/desktop_page.dart';
import 'package:punk_stream_hopper/workspace/punk_stream_app.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart' show LanPairingException;

class _DesktopFake extends DesktopController {
  @override
  Future<ViewerMonitor?> Function()? readMonitor;

  @override
  String localName = 'My computer';

  @override
  String? hostInvitation;

  @override
  List<DiscoveredPeer> devices = [];
  @override
  List<PairedDevice> offlineDevices = [];
  final monitorRates = <int?>[];
  final wakeRequests = <(String, String)>[];

  @override
  Future<void> connectSavedDevice(String id, String address, StreamDesktopSize desktopSize, {int? monitorFps}) async {
    monitorRates.add(monitorFps);
    wakeRequests.add((id, address));
    notifyListeners();
  }

  @override
  bool isWaking(String id) => wakeRequests.any((attempt) => attempt.$1 == id);

  void rediscover(String address) {
    devices = [(name: offlineDevices.single.name, address: address)];
    offlineDevices = [];
    trustedAddresses.add(address);
    notifyListeners();
  }

  @override
  bool isConnecting = false;
  @override
  bool isConnected = false;
  @override
  bool isFullscreen = false;
  @override
  DesktopStatus? statusMessage;
  @override
  double? remoteAspectRatio = 2;
  @override
  PairingRequest? pairingRequest;

  final connections = <String>[];
  final discoveredConnections = <String>[];
  final trustedAddresses = <String>{};
  final platforms = <String, String>{};

  @override
  String? platformFor(String address) => platforms[address];
  final forgotten = <String>[];

  @override
  String? pairedDeviceId(String address) => trustedAddresses.contains(address) ? 'online-id' : null;

  @override
  Future<void> forgetDevice(String id) async {
    forgotten.add(id);
    offlineDevices = offlineDevices.where((device) => device.id != id).toList();
    if (id == 'online-id') trustedAddresses.clear();
    notifyListeners();
  }

  final connectionProfiles = <StreamProfile?>[];
  final connectionDesktopSizes = <StreamDesktopSize?>[];
  final connectionTransports = <({bool tcpOnly, bool lanOnly})>[];
  final pairingDecisions = <bool>[];
  final viewerDecisions = <bool>[];
  bool withdrawn = false;
  final keys = <(int, bool)>[];
  final moves = <(double, double)>[];
  final buttons = <(int, bool, double, double)>[];
  final wheel = <(double, double)>[];
  final fullscreen = <bool>[];
  int releases = 0;
  Completer<void>? connectionGate;
  DesktopStatus? connectionError;
  DesktopStatus? hostingError;
  bool invitationNeedsConfirmation = false;

  @override
  Future<void> startHosting() async {
    statusMessage = hostingError;
    hostInvitation = hostingError == null ? 'punk://local-invitation' : null;
    notifyListeners();
  }

  @override
  Future<void> stopHosting() async {
    hostInvitation = null;
    notifyListeners();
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
  }) async {
    connections.add(invitation);
    connectionProfiles.add(profile);
    monitorRates.add(monitorFps);
    connectionDesktopSizes.add(desktopSize);
    connectionTransports.add((tcpOnly: tcpOnly, lanOnly: lanOnly));
    if (invitationNeedsConfirmation && (confirm == null || !await _confirmConnection(confirm))) {
      return;
    }
    await _finishConnection();
  }

  @override
  bool isTrustedDiscovered(String address) => trustedAddresses.contains(address);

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
  }) async {
    cancelPairing?.then((_) => withdrawn = true);
    discoveredConnections.add(address);
    connectionProfiles.add(profile);
    monitorRates.add(monitorFps);
    connectionDesktopSizes.add(desktopSize);
    connectionTransports.add((tcpOnly: tcpOnly, lanOnly: lanOnly));
    if (!isTrustedDiscovered(address) && !await _confirmConnection(confirm)) {
      return;
    }
    await _finishConnection();
  }

  Future<bool> _confirmConnection(Future<bool> Function(String code) confirm) async {
    final approved = await confirm('');
    viewerDecisions.add(approved);
    if (!approved) {
      statusMessage = const DesktopStatus(DesktopEvent.connectFailed);
      notifyListeners();
    }
    return approved;
  }

  Future<void> _finishConnection() async {
    isConnecting = true;
    notifyListeners();
    await connectionGate?.future;
    if (withdrawn) return;
    isConnecting = false;
    statusMessage = connectionError;
    isConnected = statusMessage == null;
    notifyListeners();
  }

  void updatePairingRequest(PairingRequest? request) {
    pairingRequest = request;
    notifyListeners();
  }

  @override
  void decidePairing(bool approved) {
    pairingDecisions.add(approved);
    updatePairingRequest(null);
  }

  @override
  Future<void> disconnect() async {
    isConnected = false;
    notifyListeners();
  }

  @override
  Future<void> setFullscreen(bool enabled) async {
    fullscreen.add(enabled);
    isFullscreen = enabled;
    notifyListeners();
  }

  @override
  Widget buildSurface() => const ColoredBox(key: ValueKey('testRemoteSurface'), color: Colors.blue);

  @override
  void pointerMove(double x, double y) => moves.add((x, y));

  @override
  void pointerButton(int button, bool pressed, double x, double y) => buttons.add((button, pressed, x, y));

  @override
  void scroll(double dx, double dy) => wheel.add((dx, dy));

  @override
  void key(int usbHidUsage, bool pressed) => keys.add((usbHidUsage, pressed));

  @override
  void releaseInput() => releases++;
}

void main() {
  group('$DesktopPage', () {
    late _DesktopFake controller;
    final invitation = find.byWidgetPredicate((widget) => widget is TextField && widget.decoration?.labelText == 'Connection code');
    final connect = find.widgetWithText(FilledButton, 'Connect');
    final surface = find.byKey(const ValueKey('testRemoteSurface'));

    setUp(() {
      controller = _DesktopFake();
    });

    Future<void> showWorkspace(WidgetTester tester, {Size size = const Size(1200, 800)}) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(PunkStreamApp(controller: controller, initialLanguage: 'en'));
      addTearDown(controller.dispose);
    }

    Future<void> openPairing(WidgetTester tester) async {
      await tester.tap(find.text('Add computer'));
      await tester.pumpAndSettle();
    }

    Future<void> selectSetting(WidgetTester tester, String label, String option) async {
      final field = find.byWidgetPredicate((widget) => widget is InputDecorator && widget.decoration.labelText == label);
      await tester.ensureVisible(field);
      await tester.tap(field);
      await tester.pumpAndSettle();
      await tester.tap(find.text(option).last);
      await tester.pumpAndSettle();
    }

    testWidgets('The local computer badge stays at the right edge on wide and narrow windows', (tester) async {
      await showWorkspace(tester);
      final badge = find.ancestor(of: find.byIcon(Icons.laptop_windows_outlined), matching: find.byType(DecoratedBox)).first;
      expect(tester.getRect(badge).right, tester.getRect(find.byType(Divider).first).right);
      expect(tester.getRect(find.byTooltip('Language')).right, lessThan(tester.getRect(badge).left));

      controller.localName = 'Studio workstation with an exceptionally long name';
      await tester.binding.setSurfaceSize(const Size(380, 700));
      await tester.pumpAndSettle();
      expect(tester.getRect(badge).right, tester.getRect(find.byType(Divider).first).right);
      expect(tester.widget<Text>(find.text(controller.localName)).overflow, TextOverflow.ellipsis);
    });

    testWidgets('Changing language relabels an existing error and restores system selection', (tester) async {
      addTearDown(controller.dispose);
      final choices = <String?>[];
      controller.statusMessage = const DesktopStatus(DesktopEvent.connectFailed);
      await tester.pumpWidget(PunkStreamApp(controller: controller, initialLanguage: 'en', onLanguageChanged: choices.add));
      expect(find.text('Could not connect'), findsOneWidget);
      final russian = lookupAppLocalizations(const Locale('ru'));
      await tester.tap(find.byTooltip('Language'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(russian.languageName));
      await tester.pumpAndSettle();
      expect(find.text(russian.devices), findsOneWidget);
      expect(find.text(russian.connectFailed), findsOneWidget);
      expect(find.text('Could not connect'), findsNothing);
      await tester.tap(find.byTooltip(russian.language));
      await tester.pumpAndSettle();
      await tester.tap(find.text(russian.systemLanguage));
      await tester.pumpAndSettle();
      expect(choices, ['ru', null]);
      expect(find.text('Devices'), findsOneWidget);
    });

    testWidgets('Add computer can be cancelled and reopened', (tester) async {
      await showWorkspace(tester);
      expect(invitation, findsNothing);

      await openPairing(tester);
      expect(find.text('Pair with a computer'), findsOneWidget);
      await tester.enterText(invitation, 'punk://unsent');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(invitation, findsNothing);
      expect(controller.connections, isEmpty);

      await openPairing(tester);
      expect(find.text('punk://unsent'), findsNothing);
      expect(invitation, findsOneWidget);
    });

    testWidgets('macOS requests attention once per incoming approval', (tester) async {
      const channel = MethodChannel('punk_stream_hopper/macos');
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return null;
      });
      controller.hostInvitation = 'punk://local-invitation';
      await showWorkspace(tester);
      expect(calls, isEmpty);
      final request = (name: 'Guest', address: '192.168.1.25', platform: 'linux', ended: Completer<void>().future);
      controller.updatePairingRequest(request);
      controller.updatePairingRequest(request);
      expect(calls, ['announcePairingRequest']);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deny'));
      await tester.pumpAndSettle();
      expect(calls, ['announcePairingRequest']);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('macOS asks how to close only during hosting and preserves the invitation', (tester) async {
      await showWorkspace(tester);
      const channel = MethodChannel('punk_stream_hopper/macos/window');
      Future<String> requestClose() async {
        final response = Completer<String>();
        unawaited(
          tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            channel.name,
            channel.codec.encodeMethodCall(const MethodCall('confirmHostClose')),
            (reply) => response.complete(channel.codec.decodeEnvelope(reply!) as String),
          ),
        );
        return response.future;
      }

      final prompt = find.text('Keep hosting in the background?');
      expect(await requestClose(), 'cancel');
      expect(prompt, findsNothing);
      await tester.tap(find.text('Start hosting'));
      await tester.pumpAndSettle();
      expect(find.text('Background access on this Mac'), findsNothing);
      expect(find.textContaining('TCP-DIRECT sends video without encryption'), findsOneWidget);
      final invitation = controller.hostInvitation;
      for (final (button, action) in [('Cancel', 'cancel'), ('Keep hosting', 'hide'), ('Quit', 'quit')]) {
        final response = requestClose();
        await tester.pumpAndSettle();
        expect(prompt, findsOneWidget);
        await tester.tap(find.text(button));
        await tester.pumpAndSettle();
        expect(await response, action);
        expect(prompt, findsNothing);
        expect(controller.hostInvitation, invitation);
      }
      await tester.tap(find.text('Stop hosting'));
      await tester.pumpAndSettle();
      expect(await requestClose(), 'cancel');
      expect(prompt, findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('Enabling hosting makes an invitation available on demand', (tester) async {
      await showWorkspace(tester);

      await tester.tap(find.text('Start hosting'));
      await tester.pumpAndSettle();
      expect(find.text('Connection invitation'), findsNothing);
      expect(find.text('Background access on this Mac'), findsNothing);
      expect(find.text('punk://local-invitation'), findsNothing);
      await tester.tap(find.text('Show invitation'));
      await tester.pumpAndSettle();
      expect(find.text('Connection invitation'), findsOneWidget);
      expect(find.text('punk://local-invitation'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();

      expect(find.text('punk://local-invitation'), findsNothing);
      await tester.tap(find.text('Show invitation'));
      await tester.pumpAndSettle();

      expect(find.text('punk://local-invitation'), findsOneWidget);
    });

    testWidgets('Stopping hosting while viewing preserves the outgoing session', (tester) async {
      controller.isConnected = true;
      controller.hostInvitation = 'punk://local-invitation';
      await showWorkspace(tester);
      expect(find.byTooltip('Remove virtual display'), findsNothing);

      await tester.tap(find.text('Stop hosting'));
      await tester.pumpAndSettle();

      expect(controller.hostInvitation, isNull);
      expect(surface, findsOneWidget);
      expect(find.text('Stop hosting'), findsNothing);
    });

    testWidgets('Waits for connection completion before showing a session', (tester) async {
      controller.connectionGate = Completer<void>();
      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, '  punk://remote-invitation  ');
      await tester.pump();

      await tester.tap(connect);
      await tester.pump();

      expect(controller.connections, ['punk://remote-invitation']);
      expect(controller.connectionProfiles, [null]);
      expect(find.text('Connecting…'), findsOneWidget);
      expect(surface, findsNothing);

      controller.connectionGate!.complete();
      await tester.pumpAndSettle();

      expect(surface, findsOneWidget);
      expect(invitation, findsNothing);
      expect(find.text('Add computer'), findsNothing);
    });

    testWidgets('Invitation pairing immediately requests host approval', (tester) async {
      controller.invitationNeedsConfirmation = true;
      controller.connectionGate = Completer<void>();
      await showWorkspace(tester);
      await openPairing(tester);
      expect(find.text('Host display'), findsNothing);
      await tester.enterText(invitation, 'punk://remote-invitation');
      await tester.pump();
      expect(find.text('Local network only'), findsNothing);

      await tester.tap(connect);
      await tester.pump();

      expect(controller.connections, ['punk://remote-invitation']);
      expect(controller.connectionTransports, [(tcpOnly: false, lanOnly: false)]);
      expect(find.text('492108', findRichText: true), findsNothing);
      expect(find.text('Confirm'), findsNothing);
      expect(controller.viewerDecisions, [true]);
      expect(find.text('Waiting for approval on the other computer.'), findsOneWidget);
      expect(surface, findsNothing);

      controller.connectionGate!.complete();
      await tester.pumpAndSettle();
      expect(surface, findsOneWidget);
    });

    testWidgets('Requests access once and waits for the host', (tester) async {
      controller.devices = [(name: 'Other computer', address: '192.168.1.4:44112')];
      controller.connectionGate = Completer<void>();
      await showWorkspace(tester);

      await tester.tap(find.text('Other computer'));
      await tester.pumpAndSettle();

      expect(find.text('Pair with a computer'), findsOneWidget);
      expect(find.descendant(of: find.byType(AlertDialog), matching: find.text('Other computer')), findsOneWidget);
      expect(find.descendant(of: find.byType(AlertDialog), matching: find.text('192.168.1.4:44112')), findsOneWidget);
      expect(controller.connections, isEmpty);
      expect(controller.discoveredConnections, isEmpty);
      expect(invitation, findsNothing);
      expect(find.text('Connect by invitation'), findsNothing);

      await tester.tap(find.text('Request access'));
      await tester.pump();

      expect(controller.discoveredConnections, ['192.168.1.4:44112']);
      expect(controller.connectionProfiles, [null]);
      expect(find.text('492108', findRichText: true), findsNothing);
      expect(find.text('Confirm'), findsNothing);
      expect(controller.viewerDecisions, [true]);
      expect(find.text('Waiting for approval on the other computer.'), findsOneWidget);

      controller.connectionGate!.complete();
      await tester.pumpAndSettle();
      expect(surface, findsOneWidget);
    });

    testWidgets('Timeout closes the waiting dialog and leaves the reason in the workspace', (tester) async {
      controller.devices = [(name: 'Other computer', address: '192.168.1.4:44112')];
      controller.connectionGate = Completer<void>();
      controller.connectionError = const DesktopStatus(DesktopEvent.connectFailed, error: LanPairingException(HttpStatus.requestTimeout));
      await showWorkspace(tester);
      await tester.tap(find.text('Other computer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Request access'));
      await tester.pump();
      expect(find.text('Waiting for approval on the other computer.'), findsOneWidget);

      controller.connectionGate!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Connection request timed out'), findsOneWidget);
      expect(controller.withdrawn, isFalse);
      expect(surface, findsNothing);

      await tester.tap(find.text('Other computer'));
      await tester.pumpAndSettle();
      expect(find.text('Request access'), findsOneWidget);
    });

    testWidgets('Viewer can withdraw a pending request', (tester) async {
      controller.devices = [(name: 'Other computer', address: '192.168.1.4:44112')];
      await showWorkspace(tester);
      await tester.tap(find.text('Other computer'));
      await tester.pumpAndSettle();
      controller.connectionGate = Completer<void>();
      await tester.tap(find.text('Request access'));
      await tester.pump();

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(controller.viewerDecisions, [true]);
      expect(controller.withdrawn, isTrue);
      controller.connectionGate!.complete();
      expect(find.text('Pair with a computer'), findsNothing);
      expect(surface, findsNothing);
    });

    testWidgets('Paired devices sort first across online and offline states', (tester) async {
      controller.devices = [
        (name: 'Beta', address: '192.168.0.3:9'),
        (name: 'Zulu', address: '192.168.0.2:9'),
        (name: 'alpha', address: '192.168.0.1:9'),
      ];
      controller.trustedAddresses.add('192.168.0.2:9');
      controller.platforms['192.168.0.2:9'] = 'windows';
      controller.platforms['192.168.0.1:9'] = 'linux';
      controller.offlineDevices = [(id: 'offline', name: 'studio', platform: 'macos', wakeAddress: null)];
      await showWorkspace(tester);
      final positions = [
        for (final name in ['studio', 'Zulu', 'alpha', 'Beta']) tester.getCenter(find.text(name)).dy,
      ];
      expect(positions, orderedEquals([...positions]..sort()));
      for (final os in ['macOS', 'Windows', 'Linux']) {
        expect(find.byTooltip(os), findsOneWidget);
      }
      final row = find.ancestor(of: find.text('Zulu'), matching: find.byType(ListTile));
      expect(tester.getCenter(find.byTooltip('Windows')).dy, closeTo(tester.getCenter(row).dy, 1));
      expect(tester.getCenter(find.text('Add computer')).dy, lessThan(positions.first));
    });

    testWidgets('Forgetting a paired host requires confirmation and leaves nearby hosts discoverable', (tester) async {
      const address = '192.168.1.4:44112';
      controller.devices = [(name: 'Online Mac', address: address), (name: 'Nearby PC', address: '192.168.1.5:44112')];
      controller.trustedAddresses.add(address);
      controller.offlineDevices = [(id: 'offline-id', name: 'Offline Mac', platform: 'macos', wakeAddress: null)];
      await showWorkspace(tester, size: const Size(380, 750));
      expect(find.byTooltip('Forget Nearby PC'), findsNothing);
      final remove = find.byTooltip('Forget Online Mac');
      await tester.ensureVisible(remove);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(find.text('Forget Online Mac?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(controller.forgotten, isEmpty);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Forget'));
      await tester.pumpAndSettle();
      expect(controller.forgotten, ['online-id']);
      expect(find.text('Online Mac'), findsOneWidget);
      expect(remove, findsNothing);
      final offline = find.byTooltip('Forget Offline Mac');
      await tester.ensureVisible(offline);
      await tester.tap(offline);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Forget'));
      await tester.pumpAndSettle();
      expect(controller.forgotten, ['online-id', 'offline-id']);
      expect(find.text('Offline Mac'), findsNothing);
      expect(controller.discoveredConnections, isEmpty);
      expect(controller.wakeRequests, isEmpty);
    });

    testWidgets('An offline device uses wake setup before it reappears at a new address', (tester) async {
      controller.offlineDevices = [(id: 'paired', name: 'Studio Mac', platform: 'macos', wakeAddress: null)];
      await showWorkspace(tester);
      expect(find.text('No devices yet'), findsNothing);
      expect(find.textContaining('Offline'), findsOneWidget);
      await tester.tap(find.text('Studio Mac'));
      await tester.pumpAndSettle();
      expect(find.text('MAC address'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), 'bad');
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(controller.wakeRequests, isEmpty);
      expect(find.textContaining('valid network adapter'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), '02:11:22:33:44:55');
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(controller.wakeRequests, [('paired', '02:11:22:33:44:55')]);
      expect(find.textContaining('Waking up'), findsOneWidget);
      expect(controller.discoveredConnections, isEmpty);
      controller.rediscover('192.168.1.42:1234');
      await tester.pumpAndSettle();
      expect(find.text('Studio Mac'), findsOneWidget);
      expect(find.textContaining('Online'), findsOneWidget);
      expect(find.textContaining('192.168.1.42:1234'), findsOneWidget);
    });

    testWidgets('Selecting a saved adapter starts a connection without an extra action', (tester) async {
      controller.offlineDevices = [(id: 'paired', name: 'Studio Mac', platform: 'macos', wakeAddress: '02:11:22:33:44:55')];
      await showWorkspace(tester, size: const Size(380, 700));
      await tester.ensureVisible(find.text('Studio Mac'));
      await tester.tap(find.text('Studio Mac'));
      await tester.pumpAndSettle();
      expect(controller.wakeRequests, [('paired', '02:11:22:33:44:55')]);
      expect(find.byType(AlertDialog), findsNothing);
      expect(controller.discoveredConnections, isEmpty);
    });

    testWidgets('Opens a trusted session with one click', (tester) async {
      const address = '192.168.1.4:44112';
      controller.devices = [(name: 'Other computer', address: address)];
      controller.trustedAddresses.add(address);
      await showWorkspace(tester);

      await tester.tap(find.text('Other computer'));
      await tester.pumpAndSettle();

      expect(controller.discoveredConnections, [address]);
      expect(controller.connectionProfiles, [null]);
      expect(controller.connectionTransports, [(tcpOnly: false, lanOnly: false)]);
      expect(controller.viewerDecisions, isEmpty);
      expect(find.text('Pair with a computer'), findsNothing);
      expect(surface, findsOneWidget);
    });

    testWidgets('Trusted devices use automatic routing without a display selector', (tester) async {
      const address = '192.168.1.4:44112';
      controller.devices = [(name: 'Other computer', address: address)];
      controller.trustedAddresses.add(address);
      await showWorkspace(tester);

      await tester.tap(find.byTooltip('Connection settings for Other computer'));
      await tester.pumpAndSettle();
      expect(controller.discoveredConnections, isEmpty);
      expect(find.text('Connect to a computer'), findsOneWidget);
      expect(invitation, findsNothing);
      expect(find.text('Connect by invitation'), findsNothing);
      expect(find.text('Host display'), findsNothing);
      expect(find.text('Local network only'), findsNothing);
      await tester.tap(connect);
      await tester.pumpAndSettle();

      expect(controller.discoveredConnections, [address]);
      expect(controller.connectionTransports, [(tcpOnly: false, lanOnly: false)]);
      expect(controller.viewerDecisions, isEmpty);
      expect(surface, findsOneWidget);
    });

    testWidgets('Shows trusted connection failures in the workspace', (tester) async {
      const address = '192.168.1.4:44112';
      controller.devices = [(name: 'Other computer', address: address)];
      controller.trustedAddresses.add(address);
      controller.connectionError = const DesktopStatus(DesktopEvent.connectFailed);
      await showWorkspace(tester);

      await tester.tap(find.text('Other computer'));
      await tester.pumpAndSettle();

      expect(find.text('Could not connect'), findsOneWidget);
      expect(find.text('Pair with a computer'), findsNothing);
      expect(surface, findsNothing);
    });

    testWidgets('Unmirrored primary uses the viewer monitor at connect time, including rotation', (tester) async {
      const address = '192.168.1.4:44112';
      controller.devices = [(name: 'Studio Mac', address: address)];
      controller.trustedAddresses.add(address);
      var monitor = (width: 1440, height: 2560, refreshRate: 60);
      controller.readMonitor = () async => monitor;
      await showWorkspace(tester);
      await tester.tap(find.byTooltip('Connection settings for Studio Mac'));
      await tester.pumpAndSettle();
      expect(find.text('Host display'), findsNothing);
      expect(find.text('Auto (60 FPS)'), findsOneWidget);
      monitor = (width: 5120, height: 1440, refreshRate: 144);
      await tester.tap(connect);
      await tester.pumpAndSettle();

      expect(controller.connectionDesktopSizes, [(width: 5120, height: 1440)]);
      expect(controller.connectionProfiles, [null]);
      expect(controller.monitorRates, [144]);
    });

    testWidgets('Windows queries the monitor containing the window', (tester) async {
      controller.readMonitor = const WindowsDesktopControls().viewerDisplay;
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MethodChannel('punk_stream_hopper/windows');
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'viewerDisplay');
        return {'width': 5120, 'height': 1440, 'refreshRate': 120};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, 'punk://remote-invitation');
      expect(find.text('Host display'), findsNothing);
      await tester.pump();
      expect(find.text('Auto (120 FPS)'), findsOneWidget);
      await tester.tap(connect);
      await tester.pumpAndSettle();

      expect(controller.connectionDesktopSizes, [(width: 5120, height: 1440)]);
      expect(controller.connectionProfiles, [null]);
      expect(controller.monitorRates, [120]);
    });

    testWidgets('Auto refreshes the monitor even with both resolutions explicitly selected', (tester) async {
      var hz = 60;
      controller.readMonitor = () async => (width: 3840, height: 2160, refreshRate: hz);
      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, 'punk://remote-invitation');
      await selectSetting(tester, 'Desktop resolution', '3840x2160');
      await selectSetting(tester, 'Resolution', '1920x1080');
      hz = 165;
      await tester.tap(connect);
      await tester.pumpAndSettle();
      expect(controller.connectionProfiles, [(width: 1920, height: 1080, fps: 165)]);
    });

    testWidgets('Sends resolution and FPS with an invitation', (tester) async {
      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, 'punk://remote-invitation');

      await selectSetting(tester, 'Resolution', '2560x1440');
      await selectSetting(tester, 'Frame rate', '30 FPS');
      await tester.tap(connect);
      await tester.pumpAndSettle();

      expect(controller.connectionProfiles, [(width: 2560, height: 1440, fps: 30)]);
      expect(controller.connectionTransports, [(tcpOnly: false, lanOnly: false)]);
      expect(surface, findsOneWidget);
    });

    testWidgets('Reads monitor dimensions when connecting', (tester) async {
      tester.view.display.size = const Size(2560, 1440);
      addTearDown(tester.view.display.resetSize);
      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, 'punk://remote-invitation');
      tester.view.display.size = const Size(5120, 1440);
      await tester.pump();
      await tester.tap(connect);
      await tester.pumpAndSettle();

      expect(controller.connectionDesktopSizes, [(width: 5120, height: 1440)]);
      expect(controller.connectionProfiles, [null]);
    });

    testWidgets('Sends independent custom desktop and video sizes', (tester) async {
      tester.view.display.size = const Size(5120, 1440);
      addTearDown(tester.view.display.resetSize);
      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, 'punk://remote-invitation');
      await selectSetting(tester, 'Desktop resolution', 'Custom resolution');
      final desktopWidth = find.byKey(const ValueKey('desktopResolutionWidth'));
      await tester.ensureVisible(desktopWidth);
      await tester.enterText(desktopWidth, '5001');
      await tester.pump();
      expect(tester.widget<FilledButton>(connect).onPressed, isNull);

      await tester.enterText(desktopWidth, '5000');
      await tester.pump();
      await selectSetting(tester, 'Resolution', '2560x720');
      await selectSetting(tester, 'Frame rate', '60 FPS');
      await tester.tap(connect);
      await tester.pumpAndSettle();

      expect(controller.connectionDesktopSizes, [(width: 5000, height: 1440)]);
      expect(controller.connectionProfiles, [(width: 2560, height: 720, fps: 60)]);
    });

    testWidgets('Host reviews the device and approves directly while viewing', (tester) async {
      controller.isConnected = true;
      controller.hostInvitation = 'punk://local-invitation';
      await showWorkspace(tester);
      controller.updatePairingRequest((
        name: 'Guest computer',
        platform: 'linux',
        address: '192.168.1.25',
        ended: Completer<void>().future,
      ));
      await tester.pumpAndSettle();

      expect(find.text('Connection request'), findsOneWidget);
      expect(find.text('724150', findRichText: true), findsNothing);
      expect(find.text('Guest computer'), findsOneWidget);
      expect(find.textContaining('Linux  ·  192.168.1.25'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      final approve = find.widgetWithText(FilledButton, 'Allow');
      expect(controller.pairingDecisions, isEmpty);
      await tester.tap(approve);
      await tester.pumpAndSettle();

      expect(controller.pairingDecisions, [true]);
      expect(find.text('Connection request'), findsNothing);
      expect(surface, findsOneWidget);
    });

    testWidgets('Deny dismisses the host request without granting access', (tester) async {
      await showWorkspace(tester);
      controller.updatePairingRequest((name: 'Guest computer', platform: null, address: '192.168.1.25', ended: Completer<void>().future));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deny'));
      await tester.pumpAndSettle();
      expect(controller.pairingDecisions, [false]);
      expect(find.text('Connection request'), findsNothing);
    });

    testWidgets('Rejects expired requests', (tester) async {
      await showWorkspace(tester);
      controller.updatePairingRequest((
        name: 'Guest computer',
        platform: 'linux',
        address: '192.168.1.25',
        ended: Completer<void>().future,
      ));
      await tester.pumpAndSettle();
      expect(find.text('Connection request'), findsOneWidget);

      controller.updatePairingRequest(null);
      await tester.pumpAndSettle();

      expect(controller.pairingDecisions, isEmpty);
      expect(find.text('Connection request'), findsNothing);
    });

    testWidgets('Preserves the reason for a rejected connection', (tester) async {
      controller.connectionError = const DesktopStatus(DesktopEvent.connectFailed, error: FormatException());
      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, 'punk://expired');
      await tester.pump();

      await tester.tap(connect);
      await tester.pumpAndSettle();

      expect(
        find.descendant(of: find.byType(AlertDialog), matching: find.text('Check the complete PSH invitation and local IPv4 address.')),
        findsOneWidget,
      );
      expect(surface, findsNothing);
    });

    testWidgets('Keeps invitation input when the window narrows', (tester) async {
      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, 'punk://remote-invitation');

      await tester.binding.setSurfaceSize(const Size(410, 670));
      await tester.pumpAndSettle();

      expect(find.text('punk://remote-invitation'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('A single switch controls hosting', (tester) async {
      await showWorkspace(tester);
      final toggle = find.byType(SwitchListTile);

      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(find.text('Host display'), findsNothing);
      expect(find.text('Capture source'), findsNothing);
      expect(find.text('Resolution'), findsNothing);
      expect(find.text('Frame rate'), findsNothing);
      await tester.tap(find.text('Start hosting'));
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      expect(find.text('Show invitation'), findsOneWidget);
      expect(find.text('punk://local-invitation'), findsNothing);
      await tester.tap(find.text('Stop hosting'));
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(controller.hostInvitation, isNull);
    });

    testWidgets('Shows hosting errors even when scrolled', (tester) async {
      const message = 'Allow PSH under Accessibility and enable hosting again.';
      controller.hostingError = DesktopStatus(
        DesktopEvent.startFailed,
        error: PlatformException(code: 'macos_host_accessibility_permission'),
      );
      await showWorkspace(tester, size: const Size(800, 600));
      final start = find.text('Start hosting');
      await tester.ensureVisible(start);
      await tester.tap(start);
      await tester.pumpAndSettle();

      final dialog = find.byType(AlertDialog);
      expect(find.descendant(of: dialog, matching: find.text(message)), findsOneWidget);
      expect(controller.hostInvitation, isNull);
      await tester.tap(find.widgetWithText(TextButton, 'Close'));
      await tester.pumpAndSettle();

      expect(dialog, findsNothing);
    });

    testWidgets('Copies the host invitation', (tester) async {
      controller.hostInvitation = 'punk://local-invitation';
      String? clipboardText;
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboardText = (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await showWorkspace(tester);

      await tester.tap(find.text('Show invitation'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy invitation'));
      await tester.pumpAndSettle();

      expect(clipboardText, 'punk://local-invitation');
      expect(find.text('Invitation copied'), findsOneWidget);
    });

    testWidgets('Closes the surface when the session ends', (tester) async {
      controller.isConnected = true;
      await showWorkspace(tester);

      await tester.tap(find.byTooltip('End session'));
      await tester.pumpAndSettle();

      expect(surface, findsNothing);
      expect(find.text('Add computer'), findsOneWidget);
    });

    testWidgets('Full screen immediately forwards typing and plain Escape to the host', (tester) async {
      controller.isConnected = true;
      await showWorkspace(tester);

      await tester.tap(find.byTooltip('Full screen'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(controller.fullscreen, [true]);
      expect(controller.keys, [
        (PhysicalKeyboardKey.keyA.usbHidUsage, true),
        (PhysicalKeyboardKey.keyA.usbHidUsage, false),
        (PhysicalKeyboardKey.escape.usbHidUsage, true),
        (PhysicalKeyboardKey.escape.usbHidUsage, false),
      ]);
    });

    testWidgets('Shift+Escape exits full screen and releases remote input', (tester) async {
      controller.isConnected = true;
      await showWorkspace(tester);
      await tester.tap(find.byTooltip('Full screen'));
      await tester.pumpAndSettle();
      await tester.tap(surface);
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);

      expect(controller.fullscreen, [true, false]);
      expect(controller.releases, 1);
      expect(controller.keys, [(PhysicalKeyboardKey.shiftLeft.usbHidUsage, true)]);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('Shift+Escape also exits full screen with focus outside the video', (tester) async {
      controller.isConnected = true;
      await showWorkspace(tester);
      await tester.tap(find.byTooltip('Full screen'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(controller.fullscreen, [true]);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftRight);
      await tester.pumpAndSettle();

      expect(controller.fullscreen, [true, false]);
      expect(controller.keys, isEmpty);
    });

    testWidgets('Maps pointer coordinates inside the actual picture', (tester) async {
      controller.isConnected = true;
      controller.remoteAspectRatio = 3;
      await showWorkspace(tester);
      final content = tester.getRect(surface);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: content.topCenter - const Offset(0, 6));

      await mouse.moveTo(content.topCenter - const Offset(0, 3));
      await mouse.moveTo(content.center);
      await tester.pump();
      expect(controller.moves, isEmpty);

      await tester.tap(surface);
      await tester.pump();
      await mouse.moveTo(content.topLeft + Offset(content.width / 4, content.height / 2));
      await tester.pump();

      expect(controller.moves.single.$1, closeTo(0.25, 0.0001));
      expect(controller.moves.single.$2, closeTo(0.5, 0.0001));
      await mouse.removePointer();
    });

    testWidgets('Releases the mouse when dragging outside the picture', (tester) async {
      controller.isConnected = true;
      controller.remoteAspectRatio = 3;
      await showWorkspace(tester);
      final content = tester.getRect(surface);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: content.center);

      await mouse.down(content.center);
      await mouse.moveTo(content.topCenter - const Offset(0, 8));
      await mouse.up();
      await tester.pump();

      expect(controller.buttons, [(1, true, 0.5, 0.5), (1, false, 0.5, 0.5)]);
      await mouse.removePointer();
    });

    testWidgets('Only forwards scrolling over the focused frame', (tester) async {
      controller.isConnected = true;
      controller.remoteAspectRatio = 3;
      await showWorkspace(tester);
      final content = tester.getRect(surface);

      await tester.sendEventToBinding(PointerScrollEvent(position: content.center, scrollDelta: const Offset(0, 12)));
      await tester.tap(surface);
      await tester.pump();
      await tester.sendEventToBinding(
        PointerScrollEvent(position: content.topCenter - const Offset(0, 6), scrollDelta: const Offset(0, 16)),
      );
      await tester.sendEventToBinding(PointerScrollEvent(position: content.center, scrollDelta: const Offset(10, -5)));

      expect(controller.wheel, [(10.0, -5.0)]);
    });

    testWidgets('Sends physical keys after focusing the frame', (tester) async {
      controller.isConnected = true;
      await showWorkspace(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      expect(controller.keys, isEmpty);

      await tester.tap(surface);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA, physicalKey: PhysicalKeyboardKey.keyQ);

      expect(controller.keys, [(PhysicalKeyboardKey.keyQ.usbHidUsage, true), (PhysicalKeyboardKey.keyQ.usbHidUsage, false)]);
    });

    testWidgets('Releases captured input when the frame loses focus', (tester) async {
      controller.isConnected = true;
      await showWorkspace(tester);
      await tester.tap(surface);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);

      await tester.tap(find.text('Remote desktop'));
      await tester.pump();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);

      expect(controller.releases, 1);
      expect(controller.keys, [(PhysicalKeyboardKey.keyA.usbHidUsage, true)]);
    });

    testWidgets('Returning after a cancelled drag never starts a new press', (tester) async {
      controller.isConnected = true;
      controller.remoteAspectRatio = 3;
      await showWorkspace(tester);
      final content = tester.getRect(surface);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: content.center);

      await mouse.down(content.center);
      await mouse.moveTo(content.topCenter - const Offset(0, 8));
      await mouse.moveTo(content.center);
      await mouse.up();

      expect(controller.buttons, [(1, true, 0.5, 0.5), (1, false, 0.5, 0.5)]);
      await mouse.removePointer();
    });

    testWidgets('Losing focus during a drag stops forwarding pointer movement', (tester) async {
      controller.isConnected = true;
      await showWorkspace(tester);
      final center = tester.getCenter(surface);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: center);
      await mouse.down(center);
      await tester.pump();

      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pump();
      await mouse.moveTo(center + const Offset(10, 10));
      await mouse.up();

      expect(controller.releases, 1);
      expect(controller.moves, isEmpty);
      expect(controller.buttons, [(1, true, 0.5, 0.5)]);
      await mouse.removePointer();
    });

    testWidgets('Windowed video forwards Ctrl+Shift+F12 and Shift+Escape without losing focus', (tester) async {
      controller.isConnected = true;
      await showWorkspace(tester);
      await tester.tap(surface);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);

      await tester.sendKeyEvent(LogicalKeyboardKey.f12);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);

      expect(controller.releases, 0);
      expect(controller.fullscreen, isEmpty);
      expect(controller.keys, [
        (PhysicalKeyboardKey.controlLeft.usbHidUsage, true),
        (PhysicalKeyboardKey.shiftLeft.usbHidUsage, true),
        (PhysicalKeyboardKey.f12.usbHidUsage, true),
        (PhysicalKeyboardKey.f12.usbHidUsage, false),
        (PhysicalKeyboardKey.controlLeft.usbHidUsage, false),
        (PhysicalKeyboardKey.escape.usbHidUsage, true),
        (PhysicalKeyboardKey.escape.usbHidUsage, false),
        (PhysicalKeyboardKey.shiftLeft.usbHidUsage, false),
        (PhysicalKeyboardKey.keyA.usbHidUsage, true),
        (PhysicalKeyboardKey.keyA.usbHidUsage, false),
      ]);
    });

    testWidgets('Window deactivation releases keys and blocks further input', (tester) async {
      controller.isConnected = true;
      await showWorkspace(tester);
      await tester.tap(surface);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);

      expect(controller.releases, 1);
      expect(controller.keys, [(PhysicalKeyboardKey.keyA.usbHidUsage, true)]);
    });
    testWidgets('Add computer lets the viewer override only the invitation host', (tester) async {
      const secret = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
      controller.devices = [(name: 'Other computer', address: '192.168.1.4:44112')];
      await showWorkspace(tester);
      await openPairing(tester);
      final address = find.widgetWithText(TextField, 'IPv4 address (optional)');
      expect(tester.widget<TextField>(address).controller!.text, isEmpty);
      await tester.enterText(invitation, 'punk://192.168.1.80:44112#$secret');
      await tester.enterText(address, '192.168.1.44');
      await tester.pump();

      await tester.tap(connect);
      await tester.pumpAndSettle();

      expect(controller.connections, ['punk://192.168.1.44:44112#$secret']);
      expect(surface, findsOneWidget);
    });

    testWidgets('Focus synchronization does not add modifiers to D', (tester) async {
      controller.isConnected = true;
      await showWorkspace(tester);
      await tester.tap(surface);
      await tester.pump();

      void synchronizeKey(KeyEventType type, PhysicalKeyboardKey physical, LogicalKeyboardKey logical) {
        tester.binding.platformDispatcher.onKeyData!(
          KeyData(
            timeStamp: Duration.zero,
            type: type,
            physical: physical.usbHidUsage,
            logical: logical.keyId,
            character: null,
            synthesized: true,
          ),
        );
      }

      synchronizeKey(KeyEventType.down, PhysicalKeyboardKey.metaLeft, LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
      synchronizeKey(KeyEventType.up, PhysicalKeyboardKey.metaLeft, LogicalKeyboardKey.metaLeft);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      synchronizeKey(KeyEventType.up, PhysicalKeyboardKey.altLeft, LogicalKeyboardKey.altLeft);
      expect(controller.keys, [
        (PhysicalKeyboardKey.keyD.usbHidUsage, true),
        (PhysicalKeyboardKey.keyD.usbHidUsage, false),
        (PhysicalKeyboardKey.altLeft.usbHidUsage, true),
        (PhysicalKeyboardKey.altLeft.usbHidUsage, false),
      ]);
    });

    testWidgets('Forwards physical key repeats in the active frame', (tester) async {
      controller.isConnected = true;
      await showWorkspace(tester);
      await tester.tap(surface);
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);

      expect(controller.keys, [
        (PhysicalKeyboardKey.keyA.usbHidUsage, true),
        (PhysicalKeyboardKey.keyA.usbHidUsage, true),
        (PhysicalKeyboardKey.keyA.usbHidUsage, false),
      ]);
    });

    testWidgets('Waits for the first frame before accepting input', (tester) async {
      controller.isConnected = true;
      controller.remoteAspectRatio = null;
      await showWorkspace(tester);

      expect(find.text('Waiting for video…'), findsOneWidget);
      expect(surface, findsNothing);
    });
  });
}
