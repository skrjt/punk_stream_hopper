import 'dart:async';
import 'dart:ui' show KeyData, KeyEventType;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/workspace/desktop_controller.dart';
import 'package:punk_stream_hopper/workspace/desktop_page.dart';
import 'package:punk_stream_hopper/workspace/punk_stream_app.dart';
import 'package:stream_core/stream_core.dart';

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
  @override
  ({String name, String code})? pairingRequest;

  final connections = <String>[];
  final discoveredConnections = <String>[];
  final trustedAddresses = <String>{};
  final connectionProfiles = <StreamProfile?>[];
  final connectionDesktopSizes = <StreamDesktopSize?>[];
  final connectionDisplayModes = <StreamDisplayMode?>[];
  final connectionTransports = <({bool tcpOnly, bool lanOnly})>[];
  final pairingDecisions = <bool>[];
  final viewerDecisions = <bool>[];
  final keys = <(int, bool)>[];
  final moves = <(double, double)>[];
  final buttons = <(int, bool, double, double)>[];
  final wheel = <(double, double)>[];
  final fullscreen = <bool>[];
  int releases = 0;
  Completer<void>? connectionGate;
  String? connectionError;
  String? hostingError;
  bool invitationNeedsConfirmation = false;

  @override
  Future<void> startHosting() async {
    statusMessage = hostingError;
    hostInvitation = hostingError == null ? 'punk://local-invitation' : null;
    notifyListeners();
  }

  @override
  Future<void> stopHosting() async {
    hostInvitation = null;
    notifyListeners();
  }

  @override
  Future<void> connect(
    String invitation, {
    StreamProfile? profile,
    StreamDesktopSize? desktopSize,
    StreamDisplayMode? displayMode,
    bool tcpOnly = false,
    bool lanOnly = false,
    Future<bool> Function(String code)? confirm,
  }) async {
    connections.add(invitation);
    connectionProfiles.add(profile);
    connectionDesktopSizes.add(desktopSize);
    connectionDisplayModes.add(displayMode);
    connectionTransports.add((tcpOnly: tcpOnly, lanOnly: lanOnly));
    if (invitationNeedsConfirmation &&
        (confirm == null || !await _confirmConnection(confirm))) {
      return;
    }
    await _finishConnection();
  }

  @override
  bool isTrustedDiscovered(String address) =>
      trustedAddresses.contains(address);

  @override
  Future<void> connectDiscovered(
    String address, {
    StreamProfile? profile,
    StreamDesktopSize? desktopSize,
    StreamDisplayMode? displayMode,
    bool tcpOnly = false,
    bool lanOnly = false,
    required Future<bool> Function(String code) confirm,
  }) async {
    discoveredConnections.add(address);
    connectionProfiles.add(profile);
    connectionDesktopSizes.add(desktopSize);
    connectionDisplayModes.add(displayMode);
    connectionTransports.add((tcpOnly: tcpOnly, lanOnly: lanOnly));
    if (!isTrustedDiscovered(address) && !await _confirmConnection(confirm)) {
      return;
    }
    await _finishConnection();
  }

  Future<bool> _confirmConnection(
    Future<bool> Function(String code) confirm,
  ) async {
    final approved = await confirm('492108');
    viewerDecisions.add(approved);
    if (!approved) {
      statusMessage = 'Сопряжение отменено';
      notifyListeners();
    }
    return approved;
  }

  Future<void> _finishConnection() async {
    isConnecting = true;
    notifyListeners();
    await connectionGate?.future;
    isConnecting = false;
    statusMessage = connectionError;
    isConnected = statusMessage == null;
    notifyListeners();
  }

  void updatePairingRequest(({String name, String code})? request) {
    pairingRequest = request;
    notifyListeners();
  }

  @override
  void decidePairing(bool approved) {
    pairingDecisions.add(approved);
    updatePairingRequest(null);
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

    Future<void> selectSetting(
      WidgetTester tester,
      String label,
      String option,
    ) async {
      final field = find.byWidgetPredicate(
        (widget) =>
            widget is InputDecorator && widget.decoration.labelText == label,
      );
      await tester.ensureVisible(field);
      await tester.tap(field);
      await tester.pumpAndSettle();
      await tester.tap(find.text(option).last);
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

    testWidgets('Включение приёма оставляет приглашение доступным по запросу', (
      tester,
    ) async {
      await showWorkspace(tester);

      await tester.tap(find.text('Включить приём'));
      await tester.pumpAndSettle();
      expect(find.text('Приглашение для подключения'), findsNothing);
      expect(find.text('punk://local-invitation'), findsNothing);
      await tester.tap(find.text('Показать приглашение'));
      await tester.pumpAndSettle();
      expect(find.text('Приглашение для подключения'), findsOneWidget);
      expect(find.text('punk://local-invitation'), findsOneWidget);
      await tester.tap(find.text('Готово'));
      await tester.pumpAndSettle();

      expect(find.text('punk://local-invitation'), findsNothing);
      await tester.tap(find.text('Показать приглашение'));
      await tester.pumpAndSettle();

      expect(find.text('punk://local-invitation'), findsOneWidget);
    });

    testWidgets('Остановка приёма в просмотре сохраняет исходящий сеанс', (
      tester,
    ) async {
      controller.isConnected = true;
      controller.hostInvitation = 'punk://local-invitation';
      await showWorkspace(tester);
      expect(find.byTooltip('Удалить виртуальный дисплей'), findsNothing);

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
      expect(controller.connectionProfiles, [null]);
      expect(find.text('Подключение…'), findsOneWidget);
      expect(surface, findsNothing);

      controller.connectionGate!.complete();
      await tester.pumpAndSettle();

      expect(surface, findsOneWidget);
      expect(invitation, findsNothing);
      expect(find.text('Добавить ПК'), findsNothing);
    });

    testWidgets('Приглашение тоже ждёт подтверждения кода зрителем', (
      tester,
    ) async {
      controller.invitationNeedsConfirmation = true;
      controller.connectionGate = Completer<void>();
      await showWorkspace(tester);
      await openPairing(tester);
      await selectSetting(tester, 'Дисплей хоста', 'Основной дисплей');
      await tester.enterText(invitation, 'punk://remote-invitation');
      await tester.pump();
      final localRoute = find.text('Только локальный маршрут');
      await tester.ensureVisible(localRoute);
      await tester.tap(localRoute);

      await tester.tap(connect);
      await tester.pump();

      expect(controller.connections, ['punk://remote-invitation']);
      expect(controller.connectionDisplayModes, [StreamDisplayMode.primary]);
      expect(controller.connectionTransports, [
        (tcpOnly: false, lanOnly: true),
      ]);
      expect(find.text('492108', findRichText: true), findsOneWidget);
      expect(controller.viewerDecisions, isEmpty);
      expect(surface, findsNothing);

      await tester.tap(find.text('Подтвердить'));
      await tester.pump();

      expect(controller.viewerDecisions, [true]);
      expect(find.text('Ожидание подтверждения на другом ПК.'), findsOneWidget);
      expect(surface, findsNothing);

      controller.connectionGate!.complete();
      await tester.pumpAndSettle();
      expect(surface, findsOneWidget);
    });

    testWidgets('Показывает код зрителю и ждёт его подтверждения', (
      tester,
    ) async {
      controller.devices = [(name: 'Другой ПК', address: '192.168.1.4:44112')];
      controller.connectionGate = Completer<void>();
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
      expect(controller.discoveredConnections, isEmpty);
      expect(invitation, findsNothing);

      await tester.tap(find.text('Запросить доступ'));
      await tester.pump();

      expect(controller.discoveredConnections, ['192.168.1.4:44112']);
      expect(controller.connectionProfiles, [null]);
      expect(find.text('492108', findRichText: true), findsOneWidget);
      expect(find.text('Ожидание подтверждения на другом ПК.'), findsNothing);
      expect(controller.viewerDecisions, isEmpty);

      await tester.tap(find.text('Подтвердить'));
      await tester.pump();

      expect(controller.viewerDecisions, [true]);
      expect(find.text('Ожидание подтверждения на другом ПК.'), findsOneWidget);

      controller.connectionGate!.complete();
      await tester.pumpAndSettle();
      expect(surface, findsOneWidget);
    });

    testWidgets('Зритель может отменить сопряжение после получения кода', (
      tester,
    ) async {
      controller.devices = [(name: 'Другой ПК', address: '192.168.1.4:44112')];
      await showWorkspace(tester);
      await tester.tap(find.text('Другой ПК'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Запросить доступ'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();

      expect(controller.viewerDecisions, [false]);
      expect(find.text('Сопряжение с ПК'), findsNothing);
      expect(surface, findsNothing);
    });

    testWidgets('Доверенный компьютер открывает сеанс одним нажатием', (
      tester,
    ) async {
      const address = '192.168.1.4:44112';
      controller.devices = [(name: 'Другой ПК', address: address)];
      controller.trustedAddresses.add(address);
      await showWorkspace(tester);

      await tester.tap(find.text('Другой ПК'));
      await tester.pumpAndSettle();

      expect(controller.discoveredConnections, [address]);
      expect(controller.connectionProfiles, [null]);
      expect(controller.connectionDisplayModes, [null]);
      expect(controller.connectionTransports, [
        (tcpOnly: false, lanOnly: false),
      ]);
      expect(controller.viewerDecisions, isEmpty);
      expect(find.text('Сопряжение с ПК'), findsNothing);
      expect(surface, findsOneWidget);
    });

    testWidgets('Доверенный ПК принимает выбор дисплея и TCP', (tester) async {
      const address = '192.168.1.4:44112';
      controller.devices = [(name: 'Другой ПК', address: address)];
      controller.trustedAddresses.add(address);
      await showWorkspace(tester);

      await tester.tap(find.byTooltip('Параметры подключения к Другой ПК'));
      await tester.pumpAndSettle();
      expect(controller.discoveredConnections, isEmpty);
      expect(find.text('Подключение к ПК'), findsOneWidget);
      expect(
        find.text(
          'Windows-хост передаёт основной экран. Отдельный виртуальный '
          'дисплей доступен на macOS.',
        ),
        findsOneWidget,
      );
      await selectSetting(
        tester,
        'Дисплей хоста',
        'Отдельный виртуальный дисплей',
      );
      final localRoute = find.text('Только локальный маршрут');
      await tester.ensureVisible(localRoute);
      await tester.tap(localRoute);
      await tester.tap(connect);
      await tester.pumpAndSettle();

      expect(controller.discoveredConnections, [address]);
      expect(controller.connectionDisplayModes, [StreamDisplayMode.extended]);
      expect(controller.connectionTransports, [
        (tcpOnly: false, lanOnly: true),
      ]);
      expect(controller.viewerDecisions, isEmpty);
      expect(surface, findsOneWidget);
    });

    testWidgets('Ошибка доверенного подключения видна в хабе', (tester) async {
      const address = '192.168.1.4:44112';
      controller.devices = [(name: 'Другой ПК', address: address)];
      controller.trustedAddresses.add(address);
      controller.connectionError = 'Компьютер недоступен';
      await showWorkspace(tester);

      await tester.tap(find.text('Другой ПК'));
      await tester.pumpAndSettle();

      expect(find.text('Компьютер недоступен'), findsOneWidget);
      expect(find.text('Сопряжение с ПК'), findsNothing);
      expect(surface, findsNothing);
    });

    testWidgets('Windows запрашивает режим монитора окна', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MethodChannel('punk_stream_hopper/windows');
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'viewerDisplay');
        return {'width': 5120, 'height': 1440, 'refreshRate': 120};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, 'punk://remote-invitation');
      await selectSetting(
        tester,
        'Дисплей хоста',
        'Отдельный виртуальный дисплей',
      );
      await selectSetting(
        tester,
        'Частота кадров',
        'По частоте монитора (120 FPS)',
      );
      await tester.tap(connect);
      await tester.pumpAndSettle();

      expect(controller.connectionDesktopSizes, [(width: 5120, height: 1440)]);
      expect(controller.connectionProfiles, [
        (width: 5120, height: 1440, fps: 120),
      ]);
      expect(controller.connectionDisplayModes, [StreamDisplayMode.extended]);
    });

    testWidgets('Приглашение передаёт разрешение и FPS', (tester) async {
      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, 'punk://remote-invitation');

      await selectSetting(tester, 'Разрешение', '1440p');
      await selectSetting(tester, 'Частота кадров', '30 FPS');
      await tester.tap(connect);
      await tester.pumpAndSettle();

      expect(controller.connectionProfiles, [
        (width: 2560, height: 1440, fps: 30),
      ]);
      expect(controller.connectionTransports, [
        (tcpOnly: false, lanOnly: false),
      ]);
      expect(surface, findsOneWidget);
    });

    testWidgets('Снимает размер монитора в момент подключения', (tester) async {
      tester.view.display.size = const Size(2560, 1440);
      addTearDown(tester.view.display.resetSize);
      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, 'punk://remote-invitation');
      tester.view.display.size = const Size(5120, 1440);
      await tester.pump();
      await tester.tap(connect);
      await tester.pumpAndSettle();

      expect(controller.connectionDesktopSizes, [(width: 5120, height: 1440)]);
      expect(controller.connectionProfiles, [null]);
    });

    testWidgets('Свои размеры рабочего стола и видео передаются отдельно', (
      tester,
    ) async {
      tester.view.display.size = const Size(5120, 1440);
      addTearDown(tester.view.display.resetSize);
      await showWorkspace(tester);
      await openPairing(tester);
      await tester.enterText(invitation, 'punk://remote-invitation');
      await selectSetting(
        tester,
        'Разрешение рабочего стола',
        'Своё разрешение',
      );
      final desktopWidth = find.byKey(const ValueKey('desktopResolutionWidth'));
      await tester.ensureVisible(desktopWidth);
      await tester.enterText(desktopWidth, '5001');
      await tester.pump();
      expect(tester.widget<FilledButton>(connect).onPressed, isNull);

      await tester.enterText(desktopWidth, '5000');
      await tester.pump();
      await selectSetting(tester, 'Разрешение', '2560 × 720');
      await selectSetting(tester, 'Частота кадров', '60 FPS');
      await tester.tap(connect);
      await tester.pumpAndSettle();

      expect(controller.connectionDesktopSizes, [(width: 5000, height: 1440)]);
      expect(controller.connectionProfiles, [
        (width: 2560, height: 720, fps: 60),
      ]);
    });

    testWidgets('Хост вводит код для одобрения запроса поверх просмотра', (
      tester,
    ) async {
      controller.isConnected = true;
      controller.hostInvitation = 'punk://local-invitation';
      await showWorkspace(tester);
      controller.updatePairingRequest((name: 'Гостевой ПК', code: '724150'));
      await tester.pumpAndSettle();

      expect(find.text('Запрос на подключение'), findsOneWidget);
      expect(find.text('724150', findRichText: true), findsNothing);
      final codeField = find.widgetWithText(TextField, 'Код сопряжения');
      final approve = find.widgetWithText(FilledButton, 'Разрешить');
      expect(tester.widget<FilledButton>(approve).onPressed, isNull);

      await tester.enterText(codeField, '111111');
      await tester.pumpAndSettle();
      expect(find.text('Код не совпадает'), findsOneWidget);
      expect(tester.widget<FilledButton>(approve).onPressed, isNull);
      expect(controller.pairingDecisions, isEmpty);

      await tester.enterText(codeField, '724150');
      await tester.pumpAndSettle();
      await tester.tap(approve);
      await tester.pumpAndSettle();

      expect(controller.pairingDecisions, [true]);
      expect(find.text('Запрос на подключение'), findsNothing);
      expect(surface, findsOneWidget);
    });

    testWidgets('Не одобряет истёкший запрос на подключение', (tester) async {
      await showWorkspace(tester);
      controller.updatePairingRequest((name: 'Гостевой ПК', code: '724150'));
      await tester.pumpAndSettle();
      expect(find.text('Запрос на подключение'), findsOneWidget);

      controller.updatePairingRequest(null);
      await tester.pumpAndSettle();

      expect(controller.pairingDecisions, isEmpty);
      expect(find.text('Запрос на подключение'), findsNothing);
    });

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

    testWidgets('Включает и выключает приём одним переключателем', (
      tester,
    ) async {
      await showWorkspace(tester);
      final toggle = find.byType(SwitchListTile);

      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(find.text('Дисплей хоста'), findsNothing);
      expect(find.text('Источник захвата'), findsNothing);
      expect(find.text('Разрешение'), findsNothing);
      expect(find.text('Частота кадров'), findsNothing);
      await tester.tap(find.text('Включить приём'));
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      expect(find.text('Показать приглашение'), findsOneWidget);
      expect(find.text('punk://local-invitation'), findsNothing);
      await tester.tap(find.text('Остановить приём'));
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(controller.hostInvitation, isNull);
    });

    testWidgets('Показывает ошибку приёма, даже если хаб прокручен', (
      tester,
    ) async {
      const message = 'Разрешите управление в разделе «Универсальный доступ».';
      controller.hostingError = message;
      await showWorkspace(tester, size: const Size(800, 600));
      final start = find.text('Включить приём');
      await tester.ensureVisible(start);
      await tester.tap(start);
      await tester.pumpAndSettle();

      final dialog = find.byType(AlertDialog);
      expect(
        find.descendant(of: dialog, matching: find.text(message)),
        findsOneWidget,
      );
      expect(controller.hostInvitation, isNull);
      await tester.tap(find.widgetWithText(TextButton, 'Закрыть'));
      await tester.pumpAndSettle();

      expect(dialog, findsNothing);
    });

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
        await tester.tap(find.text('Подключиться по приглашению'));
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

    testWidgets('Синхронизация фокуса не добавляет модификаторы к D', (
      tester,
    ) async {
      controller.isConnected = true;
      await showWorkspace(tester);
      await tester.tap(surface);
      await tester.pump();

      void synchronizeKey(
        KeyEventType type,
        PhysicalKeyboardKey physical,
        LogicalKeyboardKey logical,
      ) {
        tester.binding.platformDispatcher.onKeyData!(
          KeyData(
            timeStamp: Duration.zero,
            type: type,
            physical: physical.usbHidUsage,
            logical: logical.keyId,
            character: null,
            synthesized: true,
          ),
        );
      }

      synchronizeKey(
        KeyEventType.down,
        PhysicalKeyboardKey.metaLeft,
        LogicalKeyboardKey.metaLeft,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
      synchronizeKey(
        KeyEventType.up,
        PhysicalKeyboardKey.metaLeft,
        LogicalKeyboardKey.metaLeft,
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      synchronizeKey(
        KeyEventType.up,
        PhysicalKeyboardKey.altLeft,
        LogicalKeyboardKey.altLeft,
      );
      expect(controller.keys, [
        (PhysicalKeyboardKey.keyD.usbHidUsage, true),
        (PhysicalKeyboardKey.keyD.usbHidUsage, false),
        (PhysicalKeyboardKey.altLeft.usbHidUsage, true),
        (PhysicalKeyboardKey.altLeft.usbHidUsage, false),
      ]);
    });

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
