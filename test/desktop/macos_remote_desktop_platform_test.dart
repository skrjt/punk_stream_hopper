import 'dart:async';
import 'dart:io';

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
