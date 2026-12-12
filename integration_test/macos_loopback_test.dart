import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:punk_macos/punk_macos.dart';
import 'package:punk_stream_hopper/desktop/lan_desktop_platform.dart';
import 'package:punk_stream_hopper/desktop/macos_remote_desktop_platform.dart';
import 'package:stream_core/stream_core.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'macOS передаёт текущий основной экран',
    (tester) async {
      final platform = MacOsRemoteDesktopPlatform(
        controls: const MacOsDesktopControls(),
        discovery: null,
      );
      final mainDisplay = DynamicLibrary.open(
        '/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics',
      ).lookupFunction<Uint32 Function(), int Function()>('CGMainDisplayID');
      HostSession? host;
      MediaDesktopClientSession? client;
      await tester.runAsync(() async {
        final display = mainDisplay();
        try {
          final source = await platform.pinInputTarget(
            (width: 1920, height: 1080),
            StreamDisplayMode.existing,
            refreshRate: 60,
          );
          expect(source.sourceId, '$display');
          await platform.clearInputTarget();

          host = await platform.startHosting((
            width: 1920,
            height: 1080,
            fps: 30,
          ));
          final invite = host!.invitation;
          final loopback = PairingInvitation.parse(
            invite.code.replaceFirst(invite.endpoint.host, '127.0.0.1'),
          );
          client = await platform.connect(
            loopback,
            onClosed: () {},
            displayMode: StreamDisplayMode.existing,
          );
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
    'macOS получает первый кадр и отпускает клавишу при закрытии клиента',
    (tester) async {
      const controls = MacOsDesktopControls();
      final platform = MacOsRemoteDesktopPlatform(
        controls: controls,
        discovery: null,
      );
      final coreGraphics = DynamicLibrary.open(
        '/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics',
      );
      final readKeyState = coreGraphics
          .lookupFunction<
            Bool Function(Int32, Uint16),
            bool Function(int, int)
          >('CGEventSourceKeyState');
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
          host = await platform.startHosting((
            width: 1920,
            height: 1080,
            fps: 30,
          ));
          final invite = host!.invitation;
          final loopback = PairingInvitation.parse(
            invite.code.replaceFirst(invite.endpoint.host, '127.0.0.1'),
          );
          client = await platform.connect(loopback, onClosed: () {});
          expect(client!.aspectRatioChanges.value, greaterThan(0));
        });

        final connected = client;
        if (connected == null) return;
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: connected.buildSurface(),
          ),
        );
        await tester.pump();
        expect(find.byType(Texture), findsOneWidget);

        await tester.runAsync(() async {
          expect(keyIsDown(), isFalse);
          connected.sendInput(KeyboardInput(usage, pressed: true));
          await _waitForKey(keyIsDown, expected: true);

          // Закрываем транспорт напрямую, минуя штатную команду ReleaseInput.
          await connected.close();
          await _waitForKey(keyIsDown, expected: false);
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
}

Future<void> _waitForKey(
  bool Function() keyIsDown, {
  required bool expected,
}) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    if (keyIsDown() == expected) return;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  expect(keyIsDown(), expected);
}
