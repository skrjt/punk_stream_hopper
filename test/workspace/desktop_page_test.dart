import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/workspace/desktop_controller.dart';
import 'package:punk_stream_hopper/workspace/desktop_page.dart';
import 'package:punk_stream_hopper/workspace/punk_stream_app.dart';

class _DesktopFake extends DesktopController {
  @override
  final String localName = 'Мой ПК';

  @override
  String? hostInvitation;

  @override
  List<({String name, String address})> devices = [];
  @override
  bool isConnecting = false;
  @override
  bool isConnected = false;
  @override
  bool isFullscreen = false;
  @override
  String? statusMessage;
  @override
  double? remoteAspectRatio = 2;

  final connections = <String>[];
  final keys = <(int, bool)>[];
  final moves = <(double, double)>[];
  final buttons = <(int, bool, double, double)>[];
  final wheel = <(double, double)>[];
  final fullscreen = <bool>[];
  (int width, int height, int fps)? requestedQuality;
  int releases = 0;
  Completer<void>? connectionGate;
  String? connectionError;

  @override
  Future<void> startHosting({
    required int width,
    required int height,
    required int fps,
  }) async {
    requestedQuality = (width, height, fps);
    hostInvitation = 'punk://local-invitation';
    notifyListeners();
  }

  @override
  Future<void> stopHosting() async {
    hostInvitation = null;
    notifyListeners();
  }

  @override
  Future<void> connect(String invitation) async {
    connections.add(invitation);
    isConnecting = true;
    notifyListeners();
    await connectionGate?.future;
    isConnecting = false;
    statusMessage = connectionError;
    isConnected = statusMessage == null;
    notifyListeners();
  }

  @override
  Future<void> disconnect() async {
    isConnected = false;
    notifyListeners();
  }

  @override
  Future<void> setFullscreen(bool enabled) async {
    fullscreen.add(enabled);
    isFullscreen = enabled;
    notifyListeners();
  }

  @override
  Widget buildSurface() =>
      const ColoredBox(key: ValueKey('testRemoteSurface'), color: Colors.blue);

  @override
  void pointerMove(double x, double y) => moves.add((x, y));

  @override
  void pointerButton(int button, bool pressed, double x, double y) =>
      buttons.add((button, pressed, x, y));

  @override
  void scroll(double dx, double dy) => wheel.add((dx, dy));

  @override
  void key(int usbHidUsage, bool pressed) => keys.add((usbHidUsage, pressed));

  @override
  void releaseInput() => releases++;
}

void main() {
  group('$DesktopPage', () {
    late _DesktopFake controller;
    final invitation = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          widget.decoration?.labelText == 'Код подключения',
    );
    final connect = find.widgetWithText(FilledButton, 'Подключиться');
    final surface = find.byKey(const ValueKey('testRemoteSurface'));

    setUp(() {
      controller = _DesktopFake();
    });

    Future<void> showWorkspace(
      WidgetTester tester, {
      Size size = const Size(1200, 800),
    }) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(PunkStreamApp(controller: controller));
      addTearDown(controller.dispose);
    }

    Future<void> openPairing(WidgetTester tester) async {
      await tester.tap(find.text('Добавить ПК'));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'Добавление ПК открывает диалог, который можно отменить и открыть повторно',
      (tester) async {
        await showWorkspace(tester);
        expect(invitation, findsNothing);

        await openPairing(tester);
        expect(find.text('Сопряжение с ПК'), findsOneWidget);
        await tester.enterText(invitation, 'punk://unsent');
        await tester.tap(find.text('Отмена'));
        await tester.pumpAndSettle();
        expect(invitation, findsNothing);
        expect(controller.connections, isEmpty);

        await openPairing(tester);
        expect(find.text('punk://unsent'), findsNothing);
        expect(invitation, findsOneWidget);
      },
    );

    testWidgets(
      'Приём показывает код только в диалоге и позволяет открыть его повторно',
      (tester) async {
        await showWorkspace(tester);

        await tester.tap(find.text('Включить приём'));
        await tester.pumpAndSettle();
        expect(find.text('Приглашение для подключения'), findsOneWidget);
        expect(find.text('punk://local-invitation'), findsOneWidget);
        await tester.tap(find.text('Готово'));
        await tester.pumpAndSettle();

        expect(find.text('punk://local-invitation'), findsNothing);
        await tester.tap(find.text('Показать приглашение'));
        await tester.pumpAndSettle();

        expect(find.text('punk://local-invitation'), findsOneWidget);
      },
    );

    testWidgets('Остановка приёма в просмотре сохраняет исходящий сеанс', (
      tester,
    ) async {
      controller.isConnected = true;
      controller.hostInvitation = 'punk://local-invitation';
      await showWorkspace(tester);

      await tester.tap(find.text('Остановить приём'));
      await tester.pumpAndSettle();

      expect(controller.hostInvitation, isNull);
      expect(surface, findsOneWidget);
      expect(find.text('Остановить приём'), findsNothing);
    });

    testWidgets('Показывает сеанс только после завершения подключения', (
      tester,
    ) async {
      controller.connectionGate = Completer<void>();
      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, '  punk://remote-invitation  ');
      await tester.pump();

      await tester.tap(connect);
      await tester.pump();

      expect(controller.connections, ['punk://remote-invitation']);
      expect(find.text('Подключение…'), findsOneWidget);
      expect(surface, findsNothing);

      controller.connectionGate!.complete();
      await tester.pumpAndSettle();

      expect(surface, findsOneWidget);
      expect(invitation, findsNothing);
      expect(find.text('Добавить ПК'), findsNothing);
    });

    testWidgets(
      'Выбор устройства запрашивает приглашение и не подключается по одному адресу',
      (tester) async {
        controller.devices = [
          (name: 'Другой ПК', address: '192.168.1.4:44112'),
        ];
        await showWorkspace(tester);

        await tester.tap(find.text('Другой ПК'));
        await tester.pumpAndSettle();

        expect(find.text('Сопряжение с ПК'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Другой ПК'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('192.168.1.4:44112'),
          ),
          findsOneWidget,
        );
        expect(controller.connections, isEmpty);
      },
    );

    testWidgets('Сохраняет сообщение при отказе в подключении', (tester) async {
      controller.connectionError = 'Срок приглашения истёк';
      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, 'punk://expired');
      await tester.pump();

      await tester.tap(connect);
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Срок приглашения истёк'),
        ),
        findsOneWidget,
      );
      expect(surface, findsNothing);
    });

    testWidgets('Сохраняет ввод приглашения при переходе к узкому окну', (
      tester,
    ) async {
      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, 'punk://remote-invitation');

      await tester.binding.setSurfaceSize(const Size(410, 670));
      await tester.pumpAndSettle();

      expect(find.text('punk://remote-invitation'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'Включает приём с выбранным качеством и позволяет его выключить',
      (tester) async {
        await showWorkspace(tester);

        await tester.tap(find.text('Плавность'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Включить приём'));
        await tester.pumpAndSettle();

        expect(controller.requestedQuality, (1920, 1080, 60));
        expect(find.text('punk://local-invitation'), findsOneWidget);

        await tester.tap(find.text('Готово'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Остановить приём'));
        await tester.pumpAndSettle();

        expect(find.text('punk://local-invitation'), findsNothing);
      },
    );

    testWidgets('Копирует приглашение хоста', (tester) async {
      controller.hostInvitation = 'punk://local-invitation';
      String? clipboardText;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboardText =
              (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await showWorkspace(tester);

      await tester.tap(find.text('Показать приглашение'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Скопировать приглашение'));
      await tester.pumpAndSettle();

      expect(clipboardText, 'punk://local-invitation');
      expect(find.text('Приглашение скопировано'), findsOneWidget);
    });

    testWidgets('Закрывает поверхность после завершения сеанса', (
      tester,
    ) async {
      controller.isConnected = true;
      await showWorkspace(tester);

      await tester.tap(find.byTooltip('Завершить сеанс'));
      await tester.pumpAndSettle();

      expect(surface, findsNothing);
      expect(find.text('Добавить ПК'), findsOneWidget);
    });

    testWidgets('Выходит из полноэкранного режима по Esc с панели сеанса', (
      tester,
    ) async {
      controller.isConnected = true;
      await showWorkspace(tester);

      await tester.tap(find.byTooltip('На весь экран'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(controller.fullscreen, [true, false]);
      expect(controller.keys, isEmpty);
    });

    testWidgets(
      'Пересчитывает координаты указателя внутри фактического изображения',
      (tester) async {
        controller.isConnected = true;
        controller.remoteAspectRatio = 3;
        await showWorkspace(tester);
        final content = tester.getRect(surface);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(
          location: content.topCenter - const Offset(0, 6),
        );

        await mouse.moveTo(content.topCenter - const Offset(0, 3));
        await tester.pump();
        expect(controller.moves, isEmpty);

        await mouse.moveTo(
          content.topLeft + Offset(content.width / 4, content.height / 2),
        );
        await tester.pump();

        expect(controller.moves.single.$1, closeTo(0.25, 0.0001));
        expect(controller.moves.single.$2, closeTo(0.5, 0.0001));
        await mouse.removePointer();
      },
    );

    testWidgets(
      'Отпускает кнопку мыши при выходе перетаскивания за границу изображения',
      (tester) async {
        controller.isConnected = true;
        controller.remoteAspectRatio = 3;
        await showWorkspace(tester);
        final content = tester.getRect(surface);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: content.center);

        await mouse.down(content.center);
        await mouse.moveTo(content.topCenter - const Offset(0, 8));
        await mouse.up();
        await tester.pump();

        expect(controller.buttons, [(1, true, 0.5, 0.5), (1, false, 0.5, 0.5)]);
        await mouse.removePointer();
      },
    );

    testWidgets('Передаёт прокрутку только над кадром', (tester) async {
      controller.isConnected = true;
      controller.remoteAspectRatio = 3;
      await showWorkspace(tester);
      final content = tester.getRect(surface);

      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: content.topCenter - const Offset(0, 6),
          scrollDelta: const Offset(0, 16),
        ),
      );
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: content.center,
          scrollDelta: const Offset(10, -5),
        ),
      );

      expect(controller.wheel, [(10.0, -5.0)]);
    });

    testWidgets('Передаёт физические клавиши после фокусировки кадра', (
      tester,
    ) async {
      controller.isConnected = true;
      await showWorkspace(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      expect(controller.keys, isEmpty);

      await tester.tap(surface);
      await tester.pump();
      await tester.sendKeyEvent(
        LogicalKeyboardKey.keyA,
        physicalKey: PhysicalKeyboardKey.keyQ,
      );

      expect(controller.keys, [
        (PhysicalKeyboardKey.keyQ.usbHidUsage, true),
        (PhysicalKeyboardKey.keyQ.usbHidUsage, false),
      ]);
    });

    testWidgets('Освобождает захваченный ввод при потере фокуса кадра', (
      tester,
    ) async {
      controller.isConnected = true;
      await showWorkspace(tester);
      await tester.tap(surface);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);

      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pump();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);

      expect(controller.releases, 1);
      expect(controller.keys, [(PhysicalKeyboardKey.keyA.usbHidUsage, true)]);
    });

    testWidgets(
      'Возврат указателя после отменённого перетаскивания не начинает новое нажатие',
      (tester) async {
        controller.isConnected = true;
        controller.remoteAspectRatio = 3;
        await showWorkspace(tester);
        final content = tester.getRect(surface);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: content.center);

        await mouse.down(content.center);
        await mouse.moveTo(content.topCenter - const Offset(0, 8));
        await mouse.moveTo(content.center);
        await mouse.up();

        expect(controller.buttons, [(1, true, 0.5, 0.5), (1, false, 0.5, 0.5)]);
        await mouse.removePointer();
      },
    );

    testWidgets('Сочетание Ctrl+Shift+F12 освобождает клавиатуру', (
      tester,
    ) async {
      controller.isConnected = true;
      await showWorkspace(tester);
      await tester.tap(surface);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);

      await tester.sendKeyEvent(LogicalKeyboardKey.f12);
      await tester.pump();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);

      expect(controller.releases, 1);
      expect(controller.keys, [
        (PhysicalKeyboardKey.controlLeft.usbHidUsage, true),
        (PhysicalKeyboardKey.shiftLeft.usbHidUsage, true),
      ]);
    });

    testWidgets(
      'Потеря активности окна освобождает клавишу и блокирует дальнейший ввод',
      (tester) async {
        controller.isConnected = true;
        await showWorkspace(tester);
        await tester.tap(surface);
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyB);

        expect(controller.releases, 1);
        expect(controller.keys, [(PhysicalKeyboardKey.keyA.usbHidUsage, true)]);
      },
    );
    testWidgets(
      'Предлагает обнаруженный IPv4 и заменяет только адрес приглашения',
      (tester) async {
        const secret = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
        controller.devices = [
          (name: 'Другой ПК', address: '192.168.1.4:44112'),
        ];
        await showWorkspace(tester);
        await tester.tap(find.text('Другой ПК'));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(TextField, '192.168.1.4'), findsOneWidget);
        await tester.enterText(invitation, 'punk://192.168.1.80:44112#$secret');
        await tester.enterText(find.byType(TextField).at(1), '192.168.1.44');
        await tester.pump();

        await tester.tap(connect);
        await tester.pumpAndSettle();

        expect(controller.connections, ['punk://192.168.1.44:44112#$secret']);
        expect(surface, findsOneWidget);
      },
    );

    testWidgets('Передаёт повтор физической клавиши в активном кадре', (
      tester,
    ) async {
      controller.isConnected = true;
      await showWorkspace(tester);
      await tester.tap(surface);
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);

      expect(controller.keys, [
        (PhysicalKeyboardKey.keyA.usbHidUsage, true),
        (PhysicalKeyboardKey.keyA.usbHidUsage, true),
        (PhysicalKeyboardKey.keyA.usbHidUsage, false),
      ]);
    });

    testWidgets('Ожидает первый кадр до открытия поверхности для ввода', (
      tester,
    ) async {
      controller.isConnected = true;
      controller.remoteAspectRatio = null;
      await showWorkspace(tester);

      expect(find.text('Ожидание изображения…'), findsOneWidget);
      expect(surface, findsNothing);
    });
  });
}
