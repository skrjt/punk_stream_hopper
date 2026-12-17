import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:punk_stream_hopper/desktop/desktop_controller.dart';
import 'package:punk_stream_hopper/l10n/generated/app_localizations.dart';
import 'package:punk_stream_hopper/platform/windows_desktop_controls.dart';
import 'package:punk_stream_hopper/workspace/remote_desktop_view.dart';
import 'package:stream_core/stream_core.dart';

class _FullscreenDesktop extends DesktopController {
  _FullscreenDesktop({this.isFullscreen = true, this.systemKeys});

  @override
  final Stream<KeyboardInput>? systemKeys;

  int releases = 0;

  @override
  final bool isFullscreen;

  @override
  final ValueNotifier<StreamDiagnostics?> streamDiagnostics = ValueNotifier(null);

  @override
  StreamStatisticsMode statisticsMode = StreamStatisticsMode.full;

  @override
  bool reduceQualityWhenUnfocused = true;

  @override
  bool clipboardSyncEnabled = true;

  @override
  bool hideLocalCursor = true;

  @override
  bool backgroundQualityRequested = true;

  @override
  StreamProfile? fixedStreamProfile;

  @override
  StreamProfile? requestedStreamProfile;

  final buttons = <(int, bool, double, double)>[];
  final keys = <(int, bool)>[];

  @override
  void key(int usbHidUsage, bool pressed) => keys.add((usbHidUsage, pressed));

  @override
  void releaseInput() => releases++;

  @override
  String? get hostInvitation => null;

  @override
  bool get isConnected => true;

  @override
  double get remoteAspectRatio => 16 / 9;

  Future<void> showSession(WidgetTester tester, {Locale locale = const Locale('en'), DesktopStatus? status, VoidCallback? onFullscreen}) =>
      tester.pumpWidget(
        MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: ListenableBuilder(
              listenable: this,
              builder: (_, _) => RemoteDesktopView(
                controller: this,
                status: status,
                onDisconnect: () {},
                onFullscreen: onFullscreen ?? () => fail('Unexpected full-screen change'),
                onStopHosting: null,
              ),
            ),
          ),
        ),
      );

  static StreamDiagnostics sample({double? roundTripMs, double? fps = 57, bool direct = false}) => (
    width: 3840,
    height: 2160,
    fps: fps,
    bitrateMbps: 12.5,
    jitterMs: direct ? null : 34,
    jitterBufferMs: direct ? null : 26,
    droppedFrames: direct ? null : 4,
    averageDecodeMs: 3.5,
    decoderImplementation: 'FFmpeg',
    keyFramesDecoded: 2,
    freezeCount: direct ? null : 1,
    codec: 'H.264',
    packetLossPercent: null,
    frameDeliveryMs: direct && roundTripMs != null ? 12.3 : null,
    receiverProcessingMs: direct ? null : 32.5,
    roundTripMs: roundTripMs,
    stalled: false,
    candidateProtocol: direct ? 'tcp-direct' : 'TCP',
    host: (
      captureFps: 60,
      encodedFps: 54,
      averageEncodeMs: 9.4,
      availableOutgoingMbps: 11.2,
      qualityLimitationReason: direct ? null : 'bandwidth',
      encoderImplementation: 'VideoToolbox',
      powerEfficientEncoder: null,
    ),
  );

  final requests = <StreamProfile?>[];
  Completer<void>? reply;

  @override
  Future<void> updateStreamProfile(StreamProfile? profile) async {
    requests.add(profile);
    final waiting = reply;
    reply = null;
    await waiting?.future;
    requestedStreamProfile = profile;
  }

  @override
  void setStatisticsMode(StreamStatisticsMode mode) {
    statisticsMode = mode;
    notifyListeners();
  }

  @override
  void setReduceQualityWhenUnfocused(bool enabled) {
    reduceQualityWhenUnfocused = enabled;
    notifyListeners();
  }

  @override
  void setClipboardSyncEnabled(bool enabled) {
    clipboardSyncEnabled = enabled;
    notifyListeners();
  }

  @override
  void setHideLocalCursor(bool enabled) {
    hideLocalCursor = enabled;
    notifyListeners();
  }

  @override
  void dispose() {
    streamDiagnostics.dispose();
    super.dispose();
  }

  @override
  Widget buildSurface() => const Texture(key: ValueKey('fullscreen-texture'), textureId: 1);

  @override
  void pointerMove(double x, double y) {}

  @override
  void pointerButton(int button, bool pressed, double x, double y) => buttons.add((button, pressed, x, y));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('$RemoteDesktopView', () {
    testWidgets('Only the focused image hides the pointer, including after app activation', (tester) async {
      final controller = _FullscreenDesktop(isFullscreen: false);
      addTearDown(controller.dispose);
      await controller.showSession(tester);
      await tester.pumpAndSettle();
      final center = tester.getCenter(find.byKey(const ValueKey('fullscreen-texture')));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      MouseCursor? cursor() => tester.binding.mouseTracker.debugDeviceActiveCursor(1);
      await mouse.addPointer(location: center);
      expect(cursor(), isNot(SystemMouseCursors.none));

      await mouse.down(center);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(cursor(), SystemMouseCursors.none);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      await tester.pumpAndSettle();
      expect(cursor(), isNot(SystemMouseCursors.none));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(cursor(), SystemMouseCursors.none);

      await tester.tap(find.byTooltip('Stream settings'));
      await tester.pumpAndSettle();
      expect(cursor(), isNot(SystemMouseCursors.none));
      await tester.tap(find.text('Hide local cursor'));
      expect(controller.hideLocalCursor, isFalse);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await mouse.down(center);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(controller.hideLocalCursor, isFalse);
      expect(cursor(), isNot(SystemMouseCursors.none));
      await mouse.removePointer();
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('Fullscreen hides the pointer automatically but keeps margins and controls visible', (tester) async {
      final controller = _FullscreenDesktop();
      addTearDown(controller.dispose);
      await controller.showSession(tester);
      await tester.pumpAndSettle();
      final center = tester.getCenter(find.byKey(const ValueKey('fullscreen-texture')));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      MouseCursor? cursor() => tester.binding.mouseTracker.debugDeviceActiveCursor(1);
      await mouse.addPointer(location: center);
      expect(cursor(), SystemMouseCursors.none);
      await mouse.moveTo(const Offset(10, 10));
      expect(cursor(), isNot(SystemMouseCursors.none));
      await mouse.moveTo(tester.getCenter(find.byTooltip('Show session controls')));
      await tester.pumpAndSettle();
      expect(cursor(), isNot(SystemMouseCursors.none));
      await mouse.moveTo(center);
      await tester.pumpAndSettle();
      expect(cursor(), SystemMouseCursors.none);
      await mouse.removePointer();
    });

    testWidgets('Windows logo keys join Flutter chords only while controlling the remote image', (tester) async {
      const channel = MethodChannel('punk_stream_hopper/windows/system_keys');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return null;
      });
      final controller = _FullscreenDesktop(systemKeys: const WindowsDesktopControls().systemKeys);
      addTearDown(controller.dispose);
      await controller.showSession(tester);
      await tester.pumpAndSettle();
      expect(calls, ['listen']);

      Future<void> logo({required bool right, required bool pressed}) async {
        await messenger.handlePlatformMessage(channel.name, channel.codec.encodeSuccessEnvelope([right, pressed]), (_) {});
        await tester.pump();
      }

      await logo(right: false, pressed: true);
      await logo(right: false, pressed: true);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await logo(right: false, pressed: false);
      await logo(right: true, pressed: true);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(controller.keys, [
        (0x700e3, true),
        (0x70006, true),
        (0x70006, false),
        (0x700e3, false),
        (0x700e7, true),
        (0x700e1, true),
        (0x70029, true),
        (0x70029, false),
        (0x700e1, false),
      ]);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      await tester.pump();
      expect(controller.releases, 1);
      expect(calls, ['listen', 'cancel']);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await logo(right: true, pressed: false);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
      expect(controller.keys.skip(9), [(0x70007, true), (0x70007, false)]);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(calls, ['listen', 'cancel', 'listen', 'cancel']);
    });

    testWidgets('Preserves image and input proportions at 32:9', (tester) async {
      const monitor = Size(1600, 450);
      await tester.binding.setSurfaceSize(monitor);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final controller = _FullscreenDesktop();
      addTearDown(controller.dispose);
      var exited = false;
      await controller.showSession(tester, onFullscreen: () => exited = true);

      final texture = find.byKey(const ValueKey('fullscreen-texture'));
      expect(tester.getRect(texture), const Rect.fromLTWH(400, 0, 800, 450));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      const bar = Offset(200, 337.5);
      const point = Offset(500, 337.5);
      await mouse.addPointer(location: bar);
      await mouse.down(bar);
      await mouse.moveTo(point);
      await mouse.up();
      expect(controller.buttons, isEmpty);

      await mouse.down(point);
      await mouse.moveTo(bar);
      await mouse.moveTo(point);
      await mouse.up();
      expect(controller.buttons, [(1, true, 0.125, 0.75), (1, false, 0.125, 0.75)]);

      await mouse.moveTo(tester.getCenter(find.byTooltip('Show session controls')));
      await tester.pumpAndSettle();
      final exit = tester.getCenter(find.byTooltip('Exit full screen'));
      await mouse.moveTo(exit);
      await mouse.down(exit);
      await mouse.up();
      expect(exited, isTrue);
      expect(controller.buttons, hasLength(2));
      await mouse.removePointer();
    });

    testWidgets('Full screen shows TCP control RTT and clears stale readings', (tester) async {
      final controller = _FullscreenDesktop();
      addTearDown(controller.dispose);
      controller.streamDiagnostics.value = _FullscreenDesktop.sample(roundTripMs: 1.7, direct: true);
      await controller.showSession(tester);

      final latency = find.text('TCP-DIRECT · Control latency (RTT) 1.7 ms');
      expect(latency, findsOneWidget);
      expect(tester.widget<Text>(find.text('Excellent')).style?.color, const Color(0xFF75E699));
      expect(find.text('Frame delivery ≈ 12.3 ms'), findsOneWidget);
      final screen = tester.getRect(find.byType(RemoteDesktopView));
      final row = tester.getRect(latency);
      expect(row.right, greaterThan(screen.center.dx));
      expect(row.center.dy, greaterThan(screen.center.dy));

      controller.streamDiagnostics.value = _FullscreenDesktop.sample(roundTripMs: 80, direct: true);
      await tester.pump();
      expect(find.text('Excellent'), findsNothing);
      expect(tester.widget<Text>(find.text('Fair')).style?.color, const Color(0xFFFFE066));
      expect(find.text(' · Control latency'), findsOneWidget);
      expect(find.textContaining('RTT'), findsOneWidget);

      controller.streamDiagnostics.value = _FullscreenDesktop.sample(direct: true);
      await tester.pump();
      expect(latency, findsNothing);
      expect(find.textContaining('RTT'), findsNothing);
      expect(find.text('TCP-DIRECT'), findsOneWidget);
      expect(find.textContaining('Frame delivery'), findsNothing);
      expect(find.text('Fair'), findsNothing);
      expect(find.text('Not enough data'), findsOneWidget);
    });

    testWidgets('Shift+F8 cycles only local statistics and preserves full-screen input', (tester) async {
      final controller = _FullscreenDesktop();
      addTearDown(controller.dispose);
      controller.streamDiagnostics.value = _FullscreenDesktop.sample(roundTripMs: 1.7, direct: true);
      await controller.showSession(tester, status: const DesktopStatus(DesktopEvent.temporaryTrust));
      await tester.pumpAndSettle();
      final notice = find.text('Trust lasts until you quit PSH');
      expect(find.textContaining('Secure storage'), findsNothing);
      expect(tester.getRect(notice).top, greaterThan(tester.getRect(find.text('Excellent')).bottom));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.f8);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.f8);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.f8);
      await tester.pump();

      expect(controller.statisticsMode, StreamStatisticsMode.compact);
      expect(notice, findsNothing);
      expect(find.textContaining('H.264'), findsNothing);
      final rtt = find.text('RTT 1.7 ms');
      final bitrate = find.text('12.5 Mbps');
      expect(tester.getCenter(rtt).dy, tester.getCenter(bitrate).dy);
      expect(tester.widget<Icon>(find.byIcon(Icons.circle)).color, const Color(0xFF75E699));
      controller.streamDiagnostics.value = _FullscreenDesktop.sample(direct: true);
      await tester.pump();
      expect(rtt, findsNothing);
      expect(find.text('RTT — ms'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.f8);
      await tester.pump();
      expect(controller.statisticsMode, StreamStatisticsMode.hidden);
      expect(find.textContaining('RTT'), findsNothing);
      expect(bitrate, findsNothing);
      expect(notice, findsNothing);
      expect(find.byIcon(Icons.circle), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.f8);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(controller.statisticsMode, StreamStatisticsMode.full);
      expect(notice, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.f8);
      expect(controller.keys, [
        (PhysicalKeyboardKey.shiftLeft.usbHidUsage, true),
        (PhysicalKeyboardKey.shiftLeft.usbHidUsage, false),
        (PhysicalKeyboardKey.f8.usbHidUsage, true),
        (PhysicalKeyboardKey.f8.usbHidUsage, false),
      ]);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('Compact statistics keep the actual frame rate on one line in narrow windows', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 240));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final controller = _FullscreenDesktop();
      addTearDown(controller.dispose);
      controller.setStatisticsMode(StreamStatisticsMode.compact);
      controller.streamDiagnostics.value = _FullscreenDesktop.sample(roundTripMs: 1.7, fps: 119.9);
      await controller.showSession(tester);

      final fps = find.text('120 FPS');
      expect(tester.getCenter(fps).dy, tester.getCenter(find.text('RTT 1.7 ms')).dy);
      expect(tester.getCenter(fps).dy, tester.getCenter(find.text('12.5 Mbps')).dy);
      controller.streamDiagnostics.value = _FullscreenDesktop.sample(fps: null);
      await tester.pump();
      expect(fps, findsNothing);
      expect(find.text('— FPS'), findsOneWidget);
    });

    testWidgets('Hiding statistics keeps full-screen session errors visible', (tester) async {
      final controller = _FullscreenDesktop();
      addTearDown(controller.dispose);
      controller.setStatisticsMode(StreamStatisticsMode.hidden);
      await controller.showSession(tester, status: const DesktopStatus(DesktopEvent.fullscreenFailed));
      expect(find.text(lookupAppLocalizations(const Locale('en')).fullscreenFailed), findsOneWidget);
    });

    testWidgets('Windowed statistics change immediately in the session including inside settings', (tester) async {
      final controller = _FullscreenDesktop(isFullscreen: false);
      addTearDown(controller.dispose);
      controller.streamDiagnostics.value = _FullscreenDesktop.sample(roundTripMs: 4.2);
      await controller.showSession(tester, locale: const Locale('ru'), status: const DesktopStatus(DesktopEvent.temporaryTrust));
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.f8);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftRight);
      await tester.pumpAndSettle();
      expect(find.text('RTT 4,2 мс'), findsOneWidget);
      expect(find.text('12,5 Мбит/с'), findsOneWidget);
      expect(find.textContaining('Защищённое хранилище'), findsOneWidget);

      final strings = lookupAppLocalizations(const Locale('ru'));
      await tester.tap(find.byTooltip(strings.streamSettings));
      await tester.pumpAndSettle();
      final selector = find.byType(SegmentedButton<StreamStatisticsMode>);
      expect(tester.widget<SegmentedButton<StreamStatisticsMode>>(selector).selected, {StreamStatisticsMode.compact});
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f8);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(tester.widget<SegmentedButton<StreamStatisticsMode>>(selector).selected, {StreamStatisticsMode.hidden});
      expect(controller.statisticsMode, StreamStatisticsMode.hidden);
      await tester.tap(find.text(strings.close));
      await tester.pumpAndSettle();
      expect(controller.statisticsMode, StreamStatisticsMode.hidden);
    });

    testWidgets('Fixed HEVC quality stays visible while local settings remain editable', (tester) async {
      final controller = _FullscreenDesktop(isFullscreen: false)..fixedStreamProfile = (width: 2560, height: 1440, fps: 144);
      addTearDown(controller.dispose);
      await controller.showSession(tester);
      await tester.tap(find.byTooltip('Stream settings'));
      await tester.pumpAndSettle();
      expect(find.text('2560 × 1440 · 144 FPS'), findsOneWidget);
      expect(find.text(lookupAppLocalizations(const Locale('en')).nativeResolution), findsOneWidget);
      expect(find.byKey(const ValueKey('streamVideoResolution')), findsNothing);
      await tester.tap(find.text('Sync clipboard'));
      expect(controller.clipboardSyncEnabled, isFalse);
      expect(controller.requests, isEmpty);
    });

    testWidgets('Sends only the latest pending profile and applies switches while waiting', (tester) async {
      final controller = _FullscreenDesktop(isFullscreen: false);
      addTearDown(controller.dispose);
      final reply = controller.reply = Completer<void>();
      await controller.showSession(tester);
      await tester.tap(find.byTooltip('Stream settings'));
      await tester.pumpAndSettle();

      Future<void> choose(String field, String choice) async {
        await tester.tap(find.byKey(ValueKey(field)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tap(find.text(choice).last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();
      }

      await choose('streamVideoResolution', '2560x1440');
      await tester.tap(find.text('Sync clipboard'));
      expect(controller.clipboardSyncEnabled, isFalse);
      await choose('streamVideoFrameRate', '30 FPS');
      await choose('streamVideoResolution', '1920x1080');
      expect(controller.requests, [(width: 2560, height: 1440, fps: 60)]);
      reply.complete();
      await tester.pumpAndSettle();
      expect(controller.requests, [(width: 2560, height: 1440, fps: 60), (width: 1920, height: 1080, fps: 30)]);
      expect(controller.requestedStreamProfile, controller.requests.last);
    });

    testWidgets('Rejected profile restores the accepted resolution and keeps other settings', (tester) async {
      const accepted = (width: 1920, height: 1080, fps: 60);
      final controller = _FullscreenDesktop(isFullscreen: false)..requestedStreamProfile = accepted;
      addTearDown(controller.dispose);
      final reply = controller.reply = Completer<void>();
      await controller.showSession(tester);
      await tester.tap(find.byTooltip('Stream settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hide local cursor'));
      await tester.tap(find.text('Resolution'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2560x1440').last);
      await tester.pump();
      reply.completeError(StateError('rejected'));
      await tester.pumpAndSettle();
      expect(controller.requestedStreamProfile, accepted);
      expect(find.text('1920x1080').hitTestable(), findsOneWidget);
      expect(find.text(lookupAppLocalizations(const Locale('en')).qualityRejected), findsOneWidget);
      expect(controller.hideLocalCursor, isFalse);
    });

    testWidgets('Invalid custom dimensions are not sent and do not prevent closing', (tester) async {
      final controller = _FullscreenDesktop(isFullscreen: false)..requestedStreamProfile = (width: 1600, height: 900, fps: 60);
      addTearDown(controller.dispose);
      await controller.showSession(tester);
      await tester.tap(find.byTooltip('Stream settings'));
      await tester.pumpAndSettle();
      final width = find.byKey(const ValueKey('videoResolutionWidth'));
      await tester.enterText(width, '1800');
      await tester.pumpAndSettle();
      await tester.enterText(width, '');
      await tester.pumpAndSettle();
      expect(controller.requests, [(width: 1800, height: 900, fps: 60)]);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Stream settings'), findsNothing);
    });

    testWidgets('Shows measurements and changes quality from stream settings', (tester) async {
      final controller = _FullscreenDesktop(isFullscreen: false);
      addTearDown(controller.dispose);
      controller.streamDiagnostics.value = _FullscreenDesktop.sample(roundTripMs: 4.2);
      await controller.showSession(tester);

      final measurements = find.text('3840 × 2160 · 57 FPS · 12.5 Mbps · H.264');
      expect(measurements, findsOneWidget);
      final latency = find.text('TCP · Network latency (RTT) 4.2 ms · Jitter 34.0 ms');
      expect(latency, findsOneWidget);
      expect(find.textContaining('RTT'), findsOneWidget);
      expect(tester.widget<Text>(find.text('Poor')).style?.color, const Color(0xFFFF7575));
      expect(find.text(' · Playback freeze'), findsOneWidget);
      expect(find.text('Receiver processing 32.5 ms'), findsOneWidget);
      expect(find.text('Decode 3.5 ms/frame · FFmpeg · Keyframes: 2 · Freezes: 1'), findsOneWidget);
      expect(find.text('Background · up to 15 FPS · Buffer 26.0 ms · Dropped frames: 4'), findsOneWidget);
      expect(find.text('Capture 60 FPS · Encode 54 FPS · 9.4 ms/frame · VideoToolbox'), findsOneWidget);
      expect(find.text('Estimated bandwidth 11.2 Mbps · Limited by bandwidth'), findsOneWidget);
      final texture = tester.getRect(find.byKey(const ValueKey('fullscreen-texture')));
      final statistics = tester.getRect(measurements);
      expect(statistics.center.dx, greaterThan(texture.center.dx));
      expect(statistics.center.dy, greaterThan(texture.center.dy));

      await tester.tap(find.byTooltip('Stream settings'));
      await tester.pumpAndSettle();
      expect(find.text('Display'), findsNothing);
      await tester.tap(find.text('Resolution'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2560x1440').last);
      await tester.pumpAndSettle();
      expect(find.text('Shift'), findsOneWidget);
      expect(find.text('F8'), findsOneWidget);
      await tester.tap(find.text('Hidden'));
      await tester.tap(find.text('Reduce quality when unfocused'));
      await tester.tap(find.text('Sync clipboard'));
      expect(find.text('Apply'), findsNothing);
      await tester.pumpAndSettle();

      expect(controller.requestedStreamProfile, (width: 2560, height: 1440, fps: 60));
      expect(controller.statisticsMode, StreamStatisticsMode.hidden);
      expect(controller.reduceQualityWhenUnfocused, isFalse);
      expect(controller.clipboardSyncEnabled, isFalse);
      expect(find.text('Stream settings'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Stream settings'), findsNothing);
      expect(measurements, findsNothing);
      expect(latency, findsNothing);
    });
  });
}
