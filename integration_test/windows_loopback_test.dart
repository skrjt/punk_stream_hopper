import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:punk_stream_hopper/desktop/windows_remote_desktop_platform.dart';
import 'package:punk_stream_hopper/l10n/generated/app_localizations.dart';
import 'package:punk_stream_hopper/main.dart' as app;
import 'package:punk_stream_hopper/platform/windows_desktop_controls.dart';
import 'package:stream_core/stream_core.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  group('$WindowsRemoteDesktopPlatform', () {
    testWidgets('Windows opens the workspace and displays a live invitation', (tester) async {
      await tester.runAsync(app.main);
      await tester.pumpAndSettle();
      final strings = AppLocalizations.of(tester.element(find.byType(Scaffold).first));
      final addPC = find.text(strings.addDevice);
      expect(addPC, findsOneWidget);

      await tester.tap(addPC);
      await tester.pumpAndSettle();
      expect(find.text(strings.pairComputer), findsOneWidget);
      await tester.tap(find.text(strings.cancel));
      await tester.pumpAndSettle();

      await tester.tap(find.text(strings.startHosting));
      final showInvitation = find.text(strings.showInvitation);
      for (var attempt = 0; attempt < 30 && showInvitation.evaluate().isEmpty; attempt++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.tap(showInvitation);
      final invitation = find.text(strings.invitationTitle);
      for (var attempt = 0; attempt < 30 && invitation.evaluate().isEmpty; attempt++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(invitation, findsOneWidget);
      expect(find.byWidgetPredicate((widget) => widget is SelectableText && (widget.data?.startsWith('punk://') ?? false)), findsOneWidget);

      await tester.tap(find.text(strings.done));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.stopHosting));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !Platform.isWindows);

    testWidgets(
      'Windows sends a real frame and input over loopback',
      (tester) async {
        const controls = WindowsDesktopControls();
        final platform = WindowsRemoteDesktopPlatform(controls: controls, discovery: null);
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: Center(child: Text('Punk Stream Hopper · Windows loopback'))),
          ),
        );
        await tester.pump();

        HostSession? host;
        WindowsClientSession? client;
        try {
          await tester.runAsync(() async {
            host = await platform.startHosting((width: 1280, height: 720, fps: 30));
            client = await platform.connect(host!.invitation, onClosed: () {});
          });
          final connected = client!;
          await tester.pumpWidget(MaterialApp(home: Scaffold(body: connected.buildSurface())));
          await tester.pump();

          await tester.runAsync(() async {
            await _WindowsInput.waitForFrame(connected);
            expect(connected.aspectRatioChanges.value, greaterThan(0));
            await controls.setFullscreen(true);
            try {
              await _WindowsInput.checkWindowsPointer(connected, controls);
              await _WindowsInput.checkKeyboard(connected, controls);
            } finally {
              await controls.setFullscreen(false);
            }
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
      skip: !Platform.isWindows,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}

final class _WinPoint extends Struct {
  @Int32()
  external int x;

  @Int32()
  external int y;
}

abstract final class _WindowsInput {
  static Future<void> waitForFrame(WindowsClientSession client) async {
    if (client.aspectRatioChanges.value != null) return;
    final firstFrame = Completer<void>();
    void update() {
      if (client.aspectRatioChanges.value != null && !firstFrame.isCompleted) {
        firstFrame.complete();
      }
    }

    client.aspectRatioChanges.addListener(update);
    try {
      await firstFrame.future.timeout(const Duration(seconds: 15));
    } finally {
      client.aspectRatioChanges.removeListener(update);
    }
  }

  static Future<void> checkWindowsPointer(WindowsClientSession client, WindowsDesktopControls controls) async {
    final user32 = DynamicLibrary.open('user32.dll');
    final getCursor = user32.lookupFunction<Int32 Function(Pointer<_WinPoint>), int Function(Pointer<_WinPoint>)>('GetCursorPos');
    final setCursor = user32.lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>('SetCursorPos');
    final display = await controls.primaryDisplay();
    final position = calloc<_WinPoint>();
    final original = getCursor(position) != 0 ? (position.ref.x, position.ref.y) : null;
    try {
      expect(original, isNotNull, reason: 'This test requires an interactive Windows desktop');
      final x = (display.width * 0.4).round();
      final y = (display.height * 0.6).round();
      if ((original!.$1 - x).abs() <= 4 && (original.$2 - y).abs() <= 4) {
        await controls.move(0.5, 0.5);
      }
      for (var attempt = 0; attempt < 30; attempt++) {
        client.sendInput(const MovePointer(0.4, 0.6));
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(getCursor(position), isNonZero);
        if ((position.ref.x - x).abs() <= 4 && (position.ref.y - y).abs() <= 4) {
          return;
        }
      }
      fail('Windows pointer missed ($x, $y) at ${position.ref.x}, ${position.ref.y}');
    } finally {
      if (original != null) setCursor(original.$1, original.$2);
      calloc.free(position);
    }
  }

  static Future<void> checkKeyboard(WindowsClientSession client, WindowsDesktopControls controls) async {
    final user32 = DynamicLibrary.open('user32.dll');
    final getAsyncKeyState = user32.lookupFunction<Int16 Function(Int32), int Function(int)>('GetAsyncKeyState');
    const virtualKeyF24 = 0x87;
    final usage = PhysicalKeyboardKey.f24.usbHidUsage;
    bool pressed() => getAsyncKeyState(virtualKeyF24) & 0x8000 != 0;

    try {
      expect(pressed(), isFalse);
      client.sendInput(KeyboardInput(usage, pressed: true));
      await waitForKey(pressed, expected: true);
      client.sendInput(KeyboardInput(usage, pressed: false));
      await waitForKey(pressed, expected: false);
    } finally {
      await controls.releaseAll();
    }
  }

  static Future<void> waitForKey(bool Function() keyState, {required bool expected}) async {
    for (var attempt = 0; attempt < 30; attempt++) {
      if (keyState() == expected) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(keyState(), expected, reason: 'Windows did not receive the remote key state');
  }
}
