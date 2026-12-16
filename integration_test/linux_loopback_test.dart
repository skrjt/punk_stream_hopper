import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:punk_stream_hopper/desktop/lan_desktop_platform.dart';
import 'package:punk_stream_hopper/desktop/linux_remote_desktop_platform.dart';
import 'package:punk_stream_hopper/platform/linux_desktop_controls.dart';
import 'package:stream_core/stream_core.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final unavailableAudio = Platform.environment['PULSE_SERVER'] == 'unix:/tmp/nonexistent-psh-test-pulse';
  group('$LinuxRemoteDesktopPlatform', () {
    testWidgets('Reads the GTK viewer monitor without starting capture', (tester) async {
      await tester.pumpWidget(const SizedBox.expand());
      final monitor = await const LinuxDesktopControls().viewerDisplay();
      expect(monitor, isNotNull);
      expect(monitor!.width, greaterThan(0));
      expect(monitor.height, greaterThan(0));
      expect(monitor.refreshRate, greaterThanOrEqualTo(0));
    }, skip: !Platform.isLinux);

    testWidgets('Resolves the local IPv4 route without starting capture', (tester) async {
      const controls = LinuxDesktopControls();
      expect(await controls.routeSource(Uri.parse('http://127.0.0.2:12345')), '127.0.0.1');
      expect(await controls.routeSource(Uri.parse('http://[::1]:12345')), isNull);
    }, skip: !Platform.isLinux);

    testWidgets('Reports an unavailable audio service before calling WebRTC', (tester) async {
      final linux = LinuxRemoteDesktopPlatform(controls: const LinuxDesktopControls(), discovery: null);
      final error = throwsA(isA<PlatformException>().having((error) => error.code, 'code', 'linux_audio_server'));
      final invitation = PairingInvitation.create(address: '127.0.0.1', port: 12345);
      try {
        await expectLater(linux.startHosting(automaticStreamProfile), error);
        await expectLater(linux.connect(invitation, onClosed: () {}), error);
      } finally {
        await linux.close();
      }
    }, skip: !Platform.isLinux || !unavailableAudio);
    for (final fps in [30, 120]) {
      testWidgets(
        'X11 shares a real frame with a $fps FPS target and releases a held key after disconnect',
        (tester) async {
          const controls = LinuxDesktopControls();
          final linux = LinuxRemoteDesktopPlatform(controls: controls, discovery: null);
          final keyboard = _X11Keyboard();
          final key = PhysicalKeyboardKey.f20;
          HostSession? host;
          MediaDesktopClientSession? client;
          await tester.pumpWidget(
            const Directionality(
              textDirection: TextDirection.ltr,
              child: Center(child: Text('PSH Linux loopback')),
            ),
          );
          try {
            await tester.runAsync(() async {
              final profile = (width: 1280, height: 720, fps: fps);
              host = await linux.startHosting(profile);
              final invitation = host!.invitation;
              final loopback = PairingInvitation.parse(invitation.code.replaceFirst(invitation.endpoint.host, '127.0.0.1'));
              client = await linux.connect(loopback, profile: profile, onClosed: () {}, displayMode: StreamDisplayMode.existing);
              expect(client!.aspectRatioChanges.value, greaterThan(0));
            });
            final connected = client!;
            await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: connected.buildSurface()));
            await tester.pump();
            expect(find.byType(Texture), findsOneWidget);
            await tester.runAsync(() async {
              if (fps > 60) {
                await Future<void>.delayed(const Duration(seconds: 2));
                expect(connected.streamDiagnostics.value?.codec, 'HEVC Native');
              }
              await controls.setFullscreen(true);
              await controls.setFullscreen(false);
              await keyboard.waitFor(key, pressed: false);
              connected.sendInput(KeyboardInput(key.usbHidUsage, pressed: true));
              await keyboard.waitFor(key, pressed: true);
              await connected.close();
              await keyboard.waitFor(key, pressed: false);
            });
          } finally {
            keyboard.close();
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.runAsync(() async {
              await client?.close();
              await host?.close();
              await linux.close();
            });
          }
        },
        skip: !Platform.isLinux || unavailableAudio,
        timeout: const Timeout(Duration(minutes: 2)),
      );
    }
  });
}

final class _X11Keyboard {
  _X11Keyboard() {
    if (_display == nullptr) throw StateError('The test requires an X11 session');
  }

  static final _library = DynamicLibrary.open('libX11.so.6');
  static final _open = _library.lookupFunction<Pointer<Void> Function(Pointer<Char>), Pointer<Void> Function(Pointer<Char>)>(
    'XOpenDisplay',
  );
  static final _close = _library.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>('XCloseDisplay');
  static final _query = _library.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Uint8>), int Function(Pointer<Void>, Pointer<Uint8>)>(
    'XQueryKeymap',
  );

  final _display = _open(nullptr);

  Future<void> waitFor(PhysicalKeyboardKey key, {required bool pressed}) async {
    final code = kLinuxToPhysicalKey.entries.firstWhere((entry) => entry.value == key).key;
    final keys = calloc<Uint8>(32);
    try {
      for (var attempt = 0; attempt < 100; attempt++) {
        _query(_display, keys);
        if ((keys[code ~/ 8] & (1 << (code % 8)) != 0) == pressed) return;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      fail('Timed out waiting for $key to be ${pressed ? "pressed" : "released"}');
    } finally {
      calloc.free(keys);
    }
  }

  void close() => _close(_display);
}
