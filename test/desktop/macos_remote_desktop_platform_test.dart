import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/desktop/background_host.dart';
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
        expect(calls, ['prepareHosting', 'prepareHosting']);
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
      expect(controller.backgroundHosting, isNull);
      await controller.startHosting();
      expect(controller.backgroundHosting, isFalse);
      await controller.setBackgroundHosting(true);
      expect(controller.statusMessage?.error, isA<PlatformException>());
      expect(controller.backgroundHosting, isFalse);
      expect(calls, ['prepareHosting', 'startBackgroundHosting', 'stopBackgroundHosting']);
      fail = false;
      calls.clear();
      await controller.setBackgroundHosting(true);
      await controller.setBackgroundHosting(true);
      expect(controller.backgroundHosting, isTrue);
      expect(controller.statusMessage, isNull);
      await controller.setBackgroundHosting(false);
      expect(controller.backgroundHosting, isFalse);
      await controller.setBackgroundHosting(true);
      await controller.stopHosting();
      expect(controller.backgroundHosting, isNull);
      await controller.startHosting();
      expect(controller.backgroundHosting, isFalse);
      expect(calls, [
        'startBackgroundHosting',
        'stopBackgroundHosting',
        'startBackgroundHosting',
        'stopBackgroundHosting',
        'prepareHosting',
      ]);
    });

    test('Background offers use the console only after verification and recover after a denied display', () async {
      final webRtc = WebRtcPlatform(messenger)
        ..localType = 'answer'
        ..gathersImmediately = true
        ..install();
      final calls = <String>[];
      var unavailable = true;
      messenger.setMockMethodCallHandler(targetEvents, (_) async => null);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'attachBackgroundDisplay') {
          if (unavailable) throw PlatformException(code: 'macos_host_background_display');
          return {'sourceId': '2', 'width': 1920, 'height': 1080};
        }
        return null;
      });
      final host = await macos.startHosting(profile) as BackgroundHostSession;
      addTearDown(() async {
        await host.close();
        await macos.close();
      });
      await host.setBackgroundHosting(true);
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
      expect(host.backgroundHosting, isTrue);
      expect(calls.last, 'clearInputTarget');
      unavailable = false;
      await offer(invite);
      expect(calls.last, 'attachBackgroundDisplay');
      await expectLater(host.setBackgroundHosting(false), throwsA(BackgroundHostFailure.viewerConnected));
      final used = host.invitation;
      await webRtc.peerEvent({'event': 'peerConnectionState', 'state': 'disconnected'});
      await host.setBackgroundHosting(true);
      expect(host.invitation.code, isNot(used.code));
      expect(calls.last, 'clearInputTarget');
      expect(host.backgroundHosting, isTrue);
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
        'attachBackgroundDisplay',
        'clearInputTarget',
        'attachBackgroundDisplay',
        'clearInputTarget',
        'attachBackgroundDisplay',
        'clearInputTarget',
        'stopBackgroundHosting',
      ]);
    });

    for (final mode in StreamDisplayMode.values) {
      test('Background hosting respects explicit ${mode.name} and releases only the session display', () async {
        final webRtc = WebRtcPlatform(messenger)
          ..localType = 'answer'
          ..gathersImmediately = true
          ..install();
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(targetEvents, (_) async => null);
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'attachBackgroundDisplay') return {'sourceId': '0', 'width': 1080, 'height': 1920};
          if (call.method == 'pinInputTarget') return {'sourceId': '2', 'width': 5120, 'height': 1440};
          return null;
        });
        final host = await macos.startHosting(profile) as BackgroundHostSession;
        addTearDown(() async {
          await host.close();
          await macos.close();
        });
        await host.setBackgroundHosting(true);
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
        final existing = mode == StreamDisplayMode.existing;
        expect(calls.last.method, existing ? 'attachBackgroundDisplay' : 'pinInputTarget');
        if (!existing) {
          expect(calls.last.arguments, {
            'width': 5120,
            'height': 1440,
            'primary': mode != StreamDisplayMode.extended,
            if (mode == StreamDisplayMode.virtualPrimary) 'mirror': false,
          });
        }
        final capture = webRtc.argumentsFor('getDisplayMedia').single as Map;
        expect(capture['constraints']['video']['deviceId'], {'exact': existing ? '0' : '2'});
        await webRtc.peerEvent({'event': 'peerConnectionState', 'state': 'disconnected'});
        await host.setBackgroundHosting(true);
        expect(host.backgroundHosting, isTrue);
        expect(calls.map((call) => call.method), [
          'prepareHosting',
          'startBackgroundHosting',
          existing ? 'attachBackgroundDisplay' : 'pinInputTarget',
          'clearInputTarget',
          if (!existing) 'releaseHostingDisplay',
        ]);
      });
    }

    for (final background in [false, true]) {
      for (final direct in [false, true]) {
        test('HEVC negotiates direct video only when offered (direct=$direct, background=$background)', () async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          WebRtcPlatform(messenger)
            ..localType = 'answer'
            ..gathersImmediately = true
            ..install();
          messenger.setMockMethodCallHandler(targetEvents, (_) async => null);
          messenger.setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'pinInputTarget' || call.method == 'attachBackgroundDisplay') {
              return {'sourceId': '2', 'width': 1920, 'height': 1080};
            }
            return null;
          });
          final host = await macos.startHosting(profile) as BackgroundHostSession;
          addTearDown(() async {
            await host.close();
            await macos.close();
          });
          await host.setBackgroundHosting(background);
          final invite = PairingInvitation.parse(host.invitation.code.replaceFirst(host.invitation.endpoint.host, '127.0.0.1'));
          const marker = 'a=x-punk-direct-tcp:1';
          final offer = 'v=0\r\na=x-punk-native-hevc:1\r\n${direct ? '$marker\r\n' : ''}';
          final answer = await HttpOverrides.runWithHttpOverrides(() => SignalClient.sendOffer(invite, offer), _LoopbackHttpOverrides());
          expect(answer, contains('a=x-punk-native-hevc:1'));
          expect(answer.contains(marker), direct);
        });
      }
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
            expect(call.arguments, {'width': 3440, 'height': 1440, 'primary': false});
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

      expect(calls, ['prepareHosting', 'pinInputTarget', 'clearInputTarget', 'releaseHostingDisplay']);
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
            expect((call.arguments as Map)['primary'], isTrue);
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
      expect(calls, ['prepareHosting', 'pinInputTarget', 'button', 'key', 'clearInputTarget', 'releaseHostingDisplay']);
      expect(webRtc.argumentsFor('peerConnectionClose'), hasLength(1));
      expect(webRtc.argumentsFor('streamDispose'), hasLength(1));
    });
  });
}
