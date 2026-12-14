import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/desktop/desktop_controller.dart';
import 'package:punk_stream_hopper/desktop/linux_remote_desktop_platform.dart';
import 'package:punk_stream_hopper/l10n/generated/app_localizations.dart';
import 'package:punk_stream_hopper/l10n/strings.dart';
import 'package:punk_stream_hopper/platform/linux_desktop_controls.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';

import '../support/web_rtc_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('$LinuxRemoteDesktopPlatform', () {
    const channel = MethodChannel('punk_stream_hopper/linux');
    const size = (width: 1920, height: 1080);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late LinuxRemoteDesktopPlatform linux;
    late WebRtcPlatform webRtc;
    late List<String> calls;

    setUp(() {
      linux = LinuxRemoteDesktopPlatform(controls: const LinuxDesktopControls(), discovery: null);
      webRtc = WebRtcPlatform(messenger)..install();
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return call.method == 'pinInputTarget' ? {'width': 2560, 'height': 1440} : null;
      });
    });
    tearDown(() async {
      await linux.close();
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('Uses the WebRTC screen identifier and native physical geometry', () async {
      webRtc.screenIds = [35];
      final source = await linux.pinInputTarget(size, StreamDisplayMode.primary, refreshRate: 60);
      expect(source, (sourceId: '35', width: 2560, height: 1440));
      await linux.clearInputTarget();
      expect(calls, ['checkAudioServer', 'pinInputTarget', 'clearInputTarget']);
    });

    test('Declines multiple screen sources before enabling input', () async {
      await expectLater(
        linux.pinInputTarget(size, StreamDisplayMode.existing, refreshRate: 60),
        throwsA(isA<PlatformException>().having((error) => error.code, 'code', 'linux_host_display')),
      );
      expect(calls, ['checkAudioServer']);
    });

    test('Rejects requests for virtual displays', () async {
      for (final mode in [StreamDisplayMode.virtualPrimary, StreamDisplayMode.extended]) {
        await expectLater(
          linux.pinInputTarget(size, mode, refreshRate: 60),
          throwsA(isA<SignalException>().having((error) => error.status, 'status', HttpStatus.notImplemented)),
        );
      }
      expect(calls, isEmpty);
    });

    test('Checks X11 availability before accepting connections', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'prepareHosting');
        throw PlatformException(code: 'linux_host_x11');
      });
      await expectLater(
        linux.startHosting(automaticStreamProfile),
        throwsA(isA<PlatformException>().having((error) => error.code, 'code', 'linux_host_x11')),
      );
    });

    group('Unavailable PulseAudio server', () {
      final failure = PlatformException(code: 'linux_audio_server');
      final unavailable = throwsA(isA<PlatformException>().having((error) => error.code, 'code', failure.code));

      setUp(() {
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'checkAudioServer') throw failure;
          return null;
        });
      });

      test('Stops hosting before advertising the device', () async {
        await expectLater(linux.startHosting(automaticStreamProfile), unavailable);
        expect(calls, ['prepareHosting', 'checkAudioServer']);
        expect(webRtc.calls, isEmpty);
      });

      test('Rechecks the server before enumerating capture sources', () async {
        await expectLater(linux.pinInputTarget(size, StreamDisplayMode.existing, refreshRate: 60), unavailable);
        expect(calls, ['checkAudioServer']);
        expect(webRtc.calls, isEmpty);
      });

      test('Stops viewing before initializing WebRTC without requiring X11', () async {
        final invitation = PairingInvitation.create(address: '127.0.0.1', port: 12345);
        await expectLater(linux.connect(invitation, onClosed: () {}), unavailable);
        expect(calls, ['checkAudioServer']);
        expect(webRtc.calls, isEmpty);
      });

      test('Explains how to restore the audio service in both languages', () {
        for (final event in [DesktopEvent.startFailed, DesktopEvent.connectFailed]) {
          final status = DesktopStatus(event, error: failure);
          for (final locale in AppLocalizations.supportedLocales) {
            final strings = lookupAppLocalizations(locale);
            expect(status.describe(strings), strings.linuxAudioServer);
            expect(strings.linuxAudioServer, contains('PulseAudio'));
            expect(strings.linuxAudioServer, contains('PipeWire Pulse'));
          }
        }
      });
    });
  });
}
