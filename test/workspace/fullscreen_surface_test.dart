import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:punk_stream_hopper/desktop/stream_diagnostics.dart';
import 'package:punk_stream_hopper/workspace/desktop_controller.dart';
import 'package:punk_stream_hopper/workspace/remote_desktop_view.dart';
import 'package:stream_core/stream_core.dart';

class _FullscreenDesktop extends DesktopController {
  _FullscreenDesktop({this.isFullscreen = true});

  @override
  String? get hostInvitation => null;
  @override
  final bool isFullscreen;
  @override
  bool get isConnected => true;
  @override
  double get remoteAspectRatio => 16 / 9;
  @override
  final ValueNotifier<StreamDiagnostics?> streamDiagnostics = ValueNotifier(
    null,
  );
  @override
  bool showStreamDiagnostics = true;
  @override
  StreamPresentation streamPresentation = StreamPresentation.contain;
  @override
  StreamProfile? requestedStreamProfile;

  final buttons = <(int, bool, double, double)>[];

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
  void setStreamPresentation(StreamPresentation presentation) {
    streamPresentation = presentation;
    notifyListeners();
  }

  @override
  void dispose() {
    streamDiagnostics.dispose();
    super.dispose();
  }

  @override
  Widget buildSurface() =>
      const Texture(key: ValueKey('fullscreen-texture'), textureId: 1);

  @override
  void pointerMove(double x, double y) {}

  @override
  void pointerButton(int button, bool pressed, double x, double y) =>
      buttons.add((button, pressed, x, y));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('Сохраняет пропорции кадра и области ввода в режиме 32:9', (
    tester,
  ) async {
    const monitor = Size(1600, 450);
    await tester.binding.setSurfaceSize(monitor);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = _FullscreenDesktop();
    addTearDown(controller.dispose);
    var exited = false;
    await tester.pumpWidget(
      MaterialApp(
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
    await mouse.up();
    expect(controller.buttons, [
      (1, true, 0.125, 0.75),
      (1, false, 0.125, 0.75),
    ]);

    await mouse.moveTo(
      tester.getCenter(find.byTooltip('Показать панель сеанса')),
    );
    await tester.pumpAndSettle();
    final exit = tester.getCenter(
      find.byTooltip('Выйти из полноэкранного режима'),
    );
    await mouse.moveTo(exit);
    await mouse.down(exit);
    await mouse.up();
    expect(exited, isTrue);
    expect(controller.buttons, hasLength(2));
    await mouse.removePointer();
  });

  testWidgets('Обрезает центр кадра 32:9 и сохраняет координаты ввода', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1600, 450));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = _FullscreenDesktop()
      ..streamPresentation = StreamPresentation.cover;
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RemoteDesktopView(
            controller: controller,
            status: null,
            onDisconnect: () {},
            onFullscreen: () {},
            onStopHosting: null,
          ),
        ),
      ),
    );

    final texture = find.byKey(const ValueKey('fullscreen-texture'));
    expect(tester.getRect(texture), const Rect.fromLTWH(0, -225, 1600, 900));
    expect(
      tester.getRect(
        find.ancestor(of: texture, matching: find.byType(ClipRect)).first,
      ),
      const Rect.fromLTWH(0, 0, 1600, 450),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    const point = Offset(200, 337.5);
    await mouse.addPointer(location: point);
    await mouse.down(point);
    await mouse.moveTo(const Offset(200, -10));
    await mouse.moveTo(point);
    await mouse.up();
    expect(controller.buttons, [
      (1, true, 0.125, 0.625),
      (1, false, 0.125, 0.625),
    ]);
    await mouse.removePointer();
  });

  testWidgets('Показывает измерения и меняет качество из панели стрима', (
    tester,
  ) async {
    final controller = _FullscreenDesktop(isFullscreen: false);
    addTearDown(controller.dispose);
    controller.streamDiagnostics.value = (
      width: 3840,
      height: 2160,
      fps: 57,
      bitrateMbps: 12.5,
      jitterMs: 34,
      packetLossPercent: null,
      roundTripMs: null,
      stalled: false,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: controller,
            builder: (_, _) => RemoteDesktopView(
              controller: controller,
              status: null,
              onDisconnect: () {},
              onFullscreen: () {},
              onStopHosting: null,
            ),
          ),
        ),
      ),
    );

    final measurements = find.text('3840 × 2160 · 57 FPS · 12,5 Мбит/с');
    expect(measurements, findsOneWidget);
    expect(find.text('Джиттер 34,0 мс'), findsOneWidget);
    expect(find.text('Высокий джиттер'), findsOneWidget);
    final texture = tester.getRect(
      find.byKey(const ValueKey('fullscreen-texture')),
    );
    final statistics = tester.getRect(measurements);
    expect(statistics.center.dx, greaterThan(texture.center.dx));
    expect(statistics.center.dy, greaterThan(texture.center.dy));

    await tester.tap(find.byTooltip('Настройки стрима'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Разрешение'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1440p').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отображение'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Заполнить с обрезкой').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Показывать статистику стрима'));
    await tester.tap(find.text('Применить'));
    await tester.pumpAndSettle();

    expect(controller.requestedStreamProfile, (
      width: 2560,
      height: 1440,
      fps: 60,
    ));
    expect(controller.streamPresentation, StreamPresentation.cover);
    expect(controller.showStreamDiagnostics, isFalse);
    expect(find.text('Настройки стрима'), findsNothing);
    expect(measurements, findsNothing);
  });
}
