import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:punk_stream_hopper/desktop/desktop_controller.dart';
import 'package:punk_stream_hopper/l10n/generated/app_localizations.dart';
import 'package:punk_stream_hopper/workspace/remote_desktop_view.dart';
import 'package:stream_core/stream_core.dart';

class _FullscreenDesktop extends DesktopController {
  _FullscreenDesktop({this.isFullscreen = true});

  @override
  final bool isFullscreen;

  @override
  final ValueNotifier<StreamDiagnostics?> streamDiagnostics = ValueNotifier(null);

  @override
  bool showStreamDiagnostics = true;

  @override
  bool reduceQualityWhenUnfocused = true;

  @override
  bool clipboardSyncEnabled = true;

  @override
  bool backgroundQualityRequested = true;

  @override
  StreamProfile? requestedStreamProfile;

  final buttons = <(int, bool, double, double)>[];

  @override
  String? get hostInvitation => null;

  @override
  bool get isConnected => true;

  @override
  double get remoteAspectRatio => 16 / 9;

  static StreamDiagnostics sample({double? roundTripMs, bool direct = false}) => (
    width: 3840,
    height: 2160,
    fps: 57,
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

  @override
  Future<void> updateStreamProfile(StreamProfile? profile) async {
    requestedStreamProfile = profile;
  }

  @override
  void setShowStreamDiagnostics(bool visible) {
    showStreamDiagnostics = visible;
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
    testWidgets('Preserves image and input proportions at 32:9', (tester) async {
      const monitor = Size(1600, 450);
      await tester.binding.setSurfaceSize(monitor);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final controller = _FullscreenDesktop();
      addTearDown(controller.dispose);
      var exited = false;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: RemoteDesktopView(
              controller: controller,
              status: null,
              onDisconnect: () {},
              onFullscreen: () => exited = true,
              onStopHosting: null,
            ),
          ),
        ),
      );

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
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: RemoteDesktopView(controller: controller, status: null, onDisconnect: () {}, onFullscreen: () {}, onStopHosting: null),
          ),
        ),
      );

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

    testWidgets('Shows measurements and changes quality from stream settings', (tester) async {
      final controller = _FullscreenDesktop(isFullscreen: false);
      addTearDown(controller.dispose);
      controller.streamDiagnostics.value = _FullscreenDesktop.sample(roundTripMs: 4.2);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: ListenableBuilder(
              listenable: controller,
              builder: (_, _) =>
                  RemoteDesktopView(controller: controller, status: null, onDisconnect: () {}, onFullscreen: () {}, onStopHosting: null),
            ),
          ),
        ),
      );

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
      await tester.tap(find.text('1440p').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show stream statistics'));
      await tester.tap(find.text('Reduce quality when unfocused'));
      await tester.tap(find.text('Sync clipboard'));
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();

      expect(controller.requestedStreamProfile, (width: 2560, height: 1440, fps: 60));
      expect(controller.showStreamDiagnostics, isFalse);
      expect(controller.reduceQualityWhenUnfocused, isFalse);
      expect(controller.clipboardSyncEnabled, isFalse);
      expect(find.text('Stream settings'), findsNothing);
      expect(measurements, findsNothing);
      expect(latency, findsNothing);
    });
  });
}
