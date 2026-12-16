import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:punk_stream_hopper/desktop/background_host.dart';
import 'package:punk_stream_hopper/desktop/lan_desktop_platform.dart';
import 'package:punk_stream_hopper/desktop/macos_remote_desktop_platform.dart';
import 'package:punk_stream_hopper/platform/macos_desktop_controls.dart';
import 'package:stream_core/stream_core.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  group('$MacOsRemoteDesktopPlatform', () {
    testWidgets(
      'Background hosting reuses the signed-in desktop across two connections',
      (tester) async {
        await tester.runAsync(() async {
          final platform = MacOsRemoteDesktopPlatform(controls: const MacOsDesktopControls(), discovery: null);
          final host = await platform.startHosting((width: 1920, height: 1080, fps: 30)) as BackgroundHostSession;
          try {
            await host.setBackgroundHosting(true);
            // Optional manual lock window. No passwords, keys or gestures are automated.
            const delay = int.fromEnvironment('PSH_MANUAL_LOCK_SECONDS');
            if (delay > 0) await Future<void>.delayed(const Duration(seconds: delay));
            for (var index = 0; index < 2; index++) {
              final invitation = host.invitation;
              final loopback = PairingInvitation.parse(invitation.code.replaceFirst(invitation.endpoint.host, '127.0.0.1'));
              final client = await platform.connect(loopback, onClosed: () {});
              try {
                expect(client.aspectRatioChanges.value, greaterThan(0));
                expect(host.backgroundHosting, isTrue);
              } finally {
                await client.close();
              }
              for (var i = 0; i < 100 && identical(host.invitation, invitation); i++) {
                await Future<void>.delayed(const Duration(milliseconds: 100));
              }
              expect(host.invitation.code, isNot(invitation.code));
            }
            await host.setBackgroundHosting(false);
            expect(host.backgroundHosting, isFalse);
          } finally {
            await host.close();
            await platform.close();
          }
        });
      },
      skip: !Platform.isMacOS,
      timeout: const Timeout(Duration(minutes: 3)),
    );

    testWidgets(
      'Background hosting captures an unmirrored virtual primary at the requested desktop size',
      (tester) async {
        final mainDisplay = DynamicLibrary.open('/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics')
            .lookupFunction<Uint32 Function(), int Function()>('CGMainDisplayID');
        await tester.runAsync(() async {
          final platform = MacOsRemoteDesktopPlatform(controls: const MacOsDesktopControls(), discovery: null);
          final host = await platform.startHosting((width: 1280, height: 720, fps: 30)) as BackgroundHostSession;
          try {
            final original = mainDisplay();
            await host.setBackgroundHosting(true);
            final invite = host.invitation;
            final loopback = PairingInvitation.parse(invite.code.replaceFirst(invite.endpoint.host, '127.0.0.1'));
            const desktop = (width: 1920, height: 1080);
            final client = await platform.connect(
              loopback,
              onClosed: () {},
              displayMode: StreamDisplayMode.virtualPrimary,
              desktopSize: desktop,
              profile: (width: 1280, height: 720, fps: 30),
            );
            try {
              for (var i = 0; i < 50 && client.actualDesktopSize == null; i++) {
                await Future<void>.delayed(const Duration(milliseconds: 100));
              }
              expect(client.actualDesktopSize, desktop);
              expect(mainDisplay(), isNot(original));
            } finally {
              await client.close();
            }
          } finally {
            await host.close();
            await platform.close();
          }
        });
      },
      skip: !Platform.isMacOS,
      timeout: const Timeout(Duration(minutes: 2)),
    );

    testWidgets(
      'macOS shares the current primary display',
      (tester) async {
        final platform = MacOsRemoteDesktopPlatform(controls: const MacOsDesktopControls(), discovery: null);
        final mainDisplay = DynamicLibrary.open('/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics')
            .lookupFunction<Uint32 Function(), int Function()>('CGMainDisplayID');
        HostSession? host;
        MediaDesktopClientSession? client;
        await tester.runAsync(() async {
          final display = mainDisplay();
          try {
            final source = await platform.pinInputTarget((width: 1920, height: 1080), StreamDisplayMode.existing, refreshRate: 60);
            expect(source.sourceId, '$display');
            await platform.clearInputTarget();

            host = await platform.startHosting((width: 1920, height: 1080, fps: 30));
            final invite = host!.invitation;
            final loopback = PairingInvitation.parse(invite.code.replaceFirst(invite.endpoint.host, '127.0.0.1'));
            client = await platform.connect(loopback, onClosed: () {}, displayMode: StreamDisplayMode.existing);
            expect(client!.aspectRatioChanges.value, greaterThan(0));
            expect(mainDisplay(), display);
          } finally {
            await client?.close();
            await host?.close();
            await platform.close();
          }
        });
      },
      skip: !Platform.isMacOS,
      timeout: const Timeout(Duration(minutes: 2)),
    );

    testWidgets(
      'macOS receives the first frame and releases keys on disconnect',
      (tester) async {
        const controls = MacOsDesktopControls();
        final platform = MacOsRemoteDesktopPlatform(controls: controls, discovery: null);
        final coreGraphics = DynamicLibrary.open('/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics');
        final readKeyState = coreGraphics.lookupFunction<Bool Function(Int32, Uint16), bool Function(int, int)>('CGEventSourceKeyState');
        const combinedSessionState = 0;
        const macF20 = 0x5a;
        final usage = PhysicalKeyboardKey.f20.usbHidUsage;
        bool keyIsDown() => readKeyState(combinedSessionState, macF20);

        await tester.pumpWidget(
          const Directionality(
            textDirection: TextDirection.ltr,
            child: Center(child: Text('Punk Stream Hopper · macOS loopback')),
          ),
        );

        HostSession? host;
        MediaDesktopClientSession? client;
        try {
          await tester.runAsync(() async {
            host = await platform.startHosting((width: 1920, height: 1080, fps: 30));
            final invite = host!.invitation;
            final loopback = PairingInvitation.parse(invite.code.replaceFirst(invite.endpoint.host, '127.0.0.1'));
            client = await platform.connect(loopback, onClosed: () {});
            expect(client!.aspectRatioChanges.value, greaterThan(0));
          });

          final connected = client;
          if (connected == null) return;
          await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: connected.buildSurface()));
          await tester.pump();
          expect(find.byType(Texture), findsOneWidget);

          await tester.runAsync(() async {
            expect(keyIsDown(), isFalse);
            connected.sendInput(KeyboardInput(usage, pressed: true));
            await _MacInput.waitForKey(keyIsDown, expected: true);

            // Drop the transport without sending an explicit ReleaseInput command.
            await connected.close();
            await _MacInput.waitForKey(keyIsDown, expected: false);
          });
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.runAsync(() async {
            await client?.close();
            await host?.close();
            await platform.close();
          });
        }
      },
      skip: !Platform.isMacOS,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}

abstract final class _MacInput {
  static Future<void> waitForKey(bool Function() keyIsDown, {required bool expected}) async {
    for (var attempt = 0; attempt < 100; attempt++) {
      if (keyIsDown() == expected) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(keyIsDown(), expected);
  }
}
