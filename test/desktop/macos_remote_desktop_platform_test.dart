import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/desktop/desktop_session_controller.dart';
import 'package:punk_stream_hopper/desktop/macos_remote_desktop_platform.dart';
import 'package:punk_stream_hopper/platform/macos_desktop_controls.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';

import '../support/web_rtc_platform.dart';

final class _LoopbackHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('$MacOsRemoteDesktopPlatform', () {
    const channel = MethodChannel('punk_stream_hopper/macos');
    const targetEvents = MethodChannel('punk_stream_hopper/macos/target');
    const profile = (width: 1920, height: 1080, fps: 30);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late MacOsRemoteDesktopPlatform macos;

    setUp(() {
      macos = MacOsRemoteDesktopPlatform(controls: const MacOsDesktopControls(), discovery: null);
    });
    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(targetEvents, null);
    });

    test('Reads the viewer window display without rounding to a rate preset', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'viewerDisplay');
        return {'width': 2560, 'height': 1440, 'refreshRate': 165};
      });
      expect(await const MacOsDesktopControls().viewerDisplay(), (width: 2560, height: 1440, refreshRate: 165));
    });

    test('Delivers Windows+C as Command+C and keeps Control independent', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      for (final (scan, down) in [(0xe05b, true), (0x2e, true), (0x2e, false), (0xe05b, false), (0x1d, true)]) {
        final key = kWindowsToPhysicalKey[scan]!;
        final wire = KeyboardInput(key.usbHidUsage, pressed: down).encode();
        await macos.applyInput(RemoteInput.decode(wire)!);
      }
      await macos.applyInput(const KeyboardInput(0x700ff, pressed: true));
      await macos.applyInput(const ReleaseInput());
      expect(calls.map((call) => call.method), ['key', 'key', 'key', 'key', 'key', 'releaseAll']);
      expect(calls.take(5).map((call) => call.arguments), [
        {'code': 0x37, 'pressed': true},
        {'code': 0x08, 'pressed': true},
        {'code': 0x08, 'pressed': false},
        {'code': 0x37, 'pressed': false},
        {'code': 0x3b, 'pressed': true},
      ]);
    });

    test('Reads the selected Mac adapter without waking the display', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'wakeAddress');
        expect(call.arguments, {'interface': 'en1'});
        return '02:aa:bb:cc:dd:ee';
      });
      expect((await macos.wakeTarget('en1'))?.address, '02:AA:BB:CC:DD:EE');
    });

    test('Missing adapter details do not prevent hosting', () async {
      messenger.setMockMethodCallHandler(channel, (_) async => '00:00:00:00:00:00');
      expect(await macos.wakeTarget('en0'), isNull);
      messenger.setMockMethodCallHandler(channel, (_) async => throw PlatformException(code: 'unavailable'));
      expect(await macos.wakeTarget('en0'), isNull);
    });

    for (final permission in ['screen_permission', 'accessibility_permission']) {
      test('macOS denial ($permission) appears in the workspace and prevents invitations', () async {
        final calls = <String>[];
        const message = 'Grant access in macOS settings.';
        var allowed = false;
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (!allowed) {
            throw PlatformException(code: 'macos_host_$permission', message: message);
          }
          return null;
        });
        final controller = DesktopSessionController(platform: macos, fullscreen: (_) async {});
        addTearDown(() async {
          await controller.shutdown();
          controller.dispose();
        });

        await controller.startHosting();
        expect(controller.statusMessage?.error, isA<PlatformException>().having((error) => error.code, 'code', 'macos_host_$permission'));
        expect(controller.hostInvitation, isNull);
        expect(calls, ['prepareHosting']);

        allowed = true;
        await controller.startHosting();
        expect(controller.statusMessage, isNull);
        expect(controller.hostInvitation, startsWith('punk://'));
        expect(calls, ['prepareHosting', 'prepareHosting', 'startBackgroundHosting']);
      });
    }

    test('Background access is scoped to one manually started hosting session', () async {
      final calls = <String>[];
      var fail = true;
      messenger.setMockMethodCallHandler(targetEvents, (_) async => null);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (fail && call.method == 'startBackgroundHosting') throw PlatformException(code: 'macos_host_background_display');
        return null;
      });
      final controller = DesktopSessionController(platform: macos, fullscreen: (_) async {});
      addTearDown(() async {
        await controller.shutdown();
        controller.dispose();
      });
      await controller.startHosting();
      expect(controller.hostInvitation, isNull);
      expect(controller.statusMessage?.error, isA<PlatformException>());
      expect(calls, ['prepareHosting', 'startBackgroundHosting', 'stopBackgroundHosting']);
      fail = false;
      calls.clear();
      await controller.startHosting();
      await controller.startHosting();
      expect(controller.hostInvitation, isNotNull);
      expect(controller.statusMessage, isNull);
      await controller.stopHosting();
      expect(controller.hostInvitation, isNull);
      await controller.startHosting();
      await controller.shutdown();
      expect(calls, [
        'prepareHosting',
        'startBackgroundHosting',
        'stopBackgroundHosting',
        'prepareHosting',
        'startBackgroundHosting',
        'stopBackgroundHosting',
      ]);
    });

    test('Falls back to a slower virtual display only when the fast mode is unavailable', () async {
      final rates = <int>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        final hz = (call.arguments as Map)['refreshRate'] as int;
        rates.add(hz);
        if (hz > 120) throw PlatformException(code: 'macos_host_virtual_display');
        return {'sourceId': '2', 'width': 1920, 'height': 1080};
      });
      await macos.pinInputTarget((width: 1920, height: 1080), refreshRate: 165);
      expect(rates, [165, 120]);
    });

    test('Default viewer requests an unmirrored primary without retrying as a mirrored desktop', () async {
      WebRtcPlatform(messenger)
        ..gathersImmediately = true
        ..install();
      final modes = <StreamDisplayMode?>[];
      final host = await SignalHost.open(
        bindAddress: InternetAddress.loopbackIPv4,
        advertisedAddress: '127.0.0.1',
        onOffer: (_, _) async => fail('Expected a signed display request'),
        onDesktopOffer: (_, _, mode, _) async {
          modes.add(mode);
          throw const SignalException(HttpStatus.notImplemented);
        },
      );
      addTearDown(host.close);
      addTearDown(macos.close);
      await expectLater(
        HttpOverrides.runWithHttpOverrides(() => macos.connect(host.invitation, onClosed: () {}), _LoopbackHttpOverrides()),
        throwsA(isA<SignalException>().having((e) => e.status, 'status', HttpStatus.notImplemented)),
      );
      expect(modes, [StreamDisplayMode.virtualPrimary]);
    });

    test('Background offers create a virtual display only after verification and recover after a denied display', () async {
      final webRtc = WebRtcPlatform(messenger)
        ..localType = 'answer'
        ..gathersImmediately = true
        ..install();
      final calls = <String>[];
      var unavailable = true;
      messenger.setMockMethodCallHandler(targetEvents, (_) async => null);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'pinInputTarget') {
          if (unavailable) throw PlatformException(code: 'macos_host_background_display');
          return {'sourceId': '2', 'width': 1920, 'height': 1080};
        }
        return null;
      });
      final rearmed = Completer<void>();
      final host = await macos.startDiscoverableHosting(approve: (_) async => false, onInvitationChanged: rearmed.complete);
      addTearDown(() async {
        await host.close();
        await macos.close();
      });
      final invite = PairingInvitation.parse(host.invitation.code.replaceFirst(host.invitation.endpoint.host, '127.0.0.1'));
      Future<String> offer(PairingInvitation ticket) =>
          HttpOverrides.runWithHttpOverrides(() => SignalClient.sendOffer(ticket, 'offer'), _LoopbackHttpOverrides());
      final wrong = PairingInvitation.create(address: '127.0.0.1', port: invite.endpoint.port);
      await expectLater(offer(wrong), throwsA(isA<SignalException>()));
      expect(calls, ['prepareHosting', 'startBackgroundHosting']);
      await expectLater(
        offer(invite),
        throwsA(isA<SignalException>().having((e) => e.status, 'status', SignalException.displayUnavailable)),
      );
      expect(calls.last, 'releaseHostingDisplay');
      unavailable = false;
      await offer(invite);
      expect(calls.last, 'pinInputTarget');
      final used = host.invitation;
      await webRtc.peerEvent({'event': 'peerConnectionState', 'state': 'disconnected'});
      await rearmed.future.timeout(const Duration(seconds: 3));
      expect(host.invitation.code, isNot(used.code));
      expect(calls.last, 'releaseHostingDisplay');
      final next = PairingInvitation.parse(host.invitation.code.replaceFirst(host.invitation.endpoint.host, '127.0.0.1'));
      await expectLater(offer(invite), throwsA(isA<SignalException>()));
      final reconnect = WebRtcPlatform(messenger)
        ..localType = 'answer'
        ..gathersImmediately = true
        ..install();
      await offer(next);
      await host.close();
      expect(webRtc.argumentsFor('streamDispose'), hasLength(1));
      expect(reconnect.argumentsFor('streamDispose'), hasLength(1));
      expect(calls, [
        'prepareHosting',
        'startBackgroundHosting',
        'pinInputTarget',
        'clearInputTarget',
        'releaseHostingDisplay',
        'pinInputTarget',
        'clearInputTarget',
        'releaseHostingDisplay',
        'pinInputTarget',
        'clearInputTarget',
        'releaseHostingDisplay',
        'stopBackgroundHosting',
      ]);
    });

    for (final mode in StreamDisplayMode.values) {
      test('Background hosting uses a virtual primary even for a legacy ${mode.name} request', () async {
        final webRtc = WebRtcPlatform(messenger)
          ..localType = 'answer'
          ..gathersImmediately = true
          ..install();
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(targetEvents, (_) async => null);
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'pinInputTarget') return {'sourceId': '2', 'width': 5120, 'height': 1440};
          return null;
        });
        final rearmed = Completer<void>();
        final host = await macos.startDiscoverableHosting(approve: (_) async => false, onInvitationChanged: rearmed.complete);
        addTearDown(() async {
          await host.close();
          await macos.close();
        });
        final invite = PairingInvitation.parse(host.invitation.code.replaceFirst(host.invitation.endpoint.host, '127.0.0.1'));
        await HttpOverrides.runWithHttpOverrides(
          () => SignalClient.sendOffer(
            invite,
            'offer',
            displayMode: mode,
            desktopSize: (width: 5120, height: 1440),
            profile: (width: 1280, height: 720, fps: 30),
          ),
          _LoopbackHttpOverrides(),
        );
        expect(calls.last.method, 'pinInputTarget');
        expect(calls.last.arguments, {'width': 5120, 'height': 1440, 'refreshRate': 60});
        final capture = webRtc.argumentsFor('getDisplayMedia').single as Map;
        expect(capture['constraints']['video']['deviceId'], {'exact': '2'});
        await webRtc.peerEvent({'event': 'peerConnectionState', 'state': 'disconnected'});
        await rearmed.future.timeout(const Duration(seconds: 3));
        expect(calls.map((call) => call.method), [
          'prepareHosting',
          'startBackgroundHosting',
          'pinInputTarget',
          'clearInputTarget',
          'releaseHostingDisplay',
        ]);
      });
    }

    for (final rate in [90, 120, 144]) {
      final direct = rate != 120;
      test('HEVC requests a $rate Hz desktop and encodes at $rate FPS (direct=$direct)', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        WebRtcPlatform(messenger)
          ..localType = 'answer'
          ..gathersImmediately = true
          ..install();
        messenger.setMockMethodCallHandler(targetEvents, (_) async => null);
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'pinInputTarget') {
            expect(call.arguments, {'width': 1920, 'height': 1080, 'refreshRate': rate});
            return {'sourceId': '2', 'width': 1920, 'height': 1080};
          }
          return null;
        });
        final host = await macos.startHosting(profile);
        addTearDown(() async {
          await host.close();
          await macos.close();
        });
        final invite = PairingInvitation.parse(host.invitation.code.replaceFirst(host.invitation.endpoint.host, '127.0.0.1'));
        const marker = 'a=x-punk-direct-tcp:1';
        final offer = 'v=0\r\na=x-punk-native-hevc:1\r\n${direct ? '$marker\r\n' : ''}';
        final answer = await HttpOverrides.runWithHttpOverrides(
          () => SignalClient.sendOffer(invite, offer, profile: (width: 1920, height: 1080, fps: rate)),
          _LoopbackHttpOverrides(),
        );
        expect(answer, contains('a=x-punk-native-hevc:1 1920 1080 $rate'));
        expect(answer.contains(marker), direct);
      });
    }

    test('Stopping hosting releases the display after capture', () async {
      final webRtc = WebRtcPlatform(messenger)
        ..localType = 'answer'
        ..gathersImmediately = true
        ..install();
      final calls = <String>[];
      messenger.setMockMethodCallHandler(targetEvents, (_) async => null);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'prepareHosting':
            expect(call.arguments, isNull);
          case 'pinInputTarget':
            expect(call.arguments, {'width': 3440, 'height': 1440, 'refreshRate': 60});
            return {'sourceId': '2', 'width': 3440, 'height': 1440};
          case 'releaseHostingDisplay':
            expect(webRtc.argumentsFor('streamDispose'), hasLength(1));
        }
        return null;
      });

      final host = await macos.startHosting(profile);
      addTearDown(() async {
        await host.close();
        await macos.close();
      });
      final invite = PairingInvitation.parse(host.invitation.code.replaceFirst(host.invitation.endpoint.host, '127.0.0.1'));
      await HttpOverrides.runWithHttpOverrides(
        () => SignalClient.sendOffer(
          invite,
          'offer',
          profile: (width: 2560, height: 1440, fps: 30),
          displayMode: StreamDisplayMode.extended,
          desktopSize: (width: 3440, height: 1440),
        ),
        _LoopbackHttpOverrides(),
      );

      await Future.wait([host.close(), host.close()]);

      expect(calls, [
        'prepareHosting',
        'startBackgroundHosting',
        'pinInputTarget',
        'clearInputTarget',
        'releaseHostingDisplay',
        'stopBackgroundHosting',
      ]);
    });

    test('Disconnect releases held input and cancels pending events', () async {
      final webRtc = WebRtcPlatform(messenger)
        ..localType = 'answer'
        ..gathersImmediately = true
        ..install();
      final calls = <String>[];
      final keyStarted = Completer<void>();
      final finishKey = Completer<void>();
      final cleared = Completer<void>();
      final held = <String>{};
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'pinInputTarget':
            expect((call.arguments as Map)['refreshRate'], 60);
            return {'sourceId': '2', 'width': 2560, 'height': 1440};
          case 'button':
            held.add('button');
          case 'key':
            held.add('key');
            keyStarted.complete();
            await finishKey.future;
          case 'clearInputTarget':
            held.clear();
            cleared.complete();
        }
        return null;
      });
      final host = await macos.startHosting(profile);
      addTearDown(() async {
        if (!finishKey.isCompleted) finishKey.complete();
        await host.close();
        await macos.close();
      });
      final invite = PairingInvitation.parse(host.invitation.code.replaceFirst(host.invitation.endpoint.host, '127.0.0.1'));
      await HttpOverrides.runWithHttpOverrides(() => SignalClient.sendOffer(invite, 'offer'), _LoopbackHttpOverrides());
      await webRtc.peerEvent({'event': 'didOpenDataChannel', 'id': 0, 'label': 'input', 'flutterId': 'testInput'});

      Future<void> send(String data) => webRtc.inputEvent({'event': 'dataChannelReceiveMessage', 'id': 0, 'type': 'text', 'data': data});
      await send('[1,1,true,0.5,0.5]');
      await send('[3,458756,true]');
      await keyStarted.future;
      await send('[0,0.25,0.25]');
      expect(held, {'button', 'key'});

      await webRtc.peerEvent({'event': 'peerConnectionState', 'state': 'disconnected'});
      expect(cleared.isCompleted, isFalse);
      finishKey.complete();
      await cleared.future;
      await host.close();
      expect(held, isEmpty);
      expect(calls, [
        'prepareHosting',
        'startBackgroundHosting',
        'pinInputTarget',
        'button',
        'key',
        'clearInputTarget',
        'releaseHostingDisplay',
        'stopBackgroundHosting',
      ]);
      expect(webRtc.argumentsFor('peerConnectionClose'), hasLength(1));
      expect(webRtc.argumentsFor('streamDispose'), hasLength(1));
    });
  });
}
