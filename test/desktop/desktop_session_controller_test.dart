import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/desktop/desktop_client_session.dart';
import 'package:punk_stream_hopper/desktop/desktop_session_controller.dart';
import 'package:stream_core/stream_core.dart';

class _Client implements DesktopClientSession {
  final inputs = <String>[];
  final aspect = ValueNotifier<double?>(null);
  var closed = false;

  @override
  ValueListenable<double?> get aspectRatioChanges => aspect;

  @override
  Widget buildSurface() => const SizedBox();

  @override
  Future<void> close() async => closed = true;

  @override
  void sendInput(RemoteInput input) => inputs.add(input.encode());
}

class _Platform implements RemoteDesktopPlatform<_Client>, HostGateway {
  bool hostAvailable = true;
  final entered = Completer<void>();
  final connection = Completer<_Client>();
  final deviceEvents = StreamController<List<DiscoveredPeer>>();

  @override
  String get localName => 'Офис';

  @override
  Stream<List<DiscoveredPeer>> get devices => deviceEvents.stream;

  @override
  HostGateway? get host => hostAvailable ? this : null;

  @override
  Future<_Client> connect(
    PairingInvitation invitation, {
    required void Function() onClosed,
  }) {
    entered.complete();
    return connection.future;
  }

  @override
  Future<HostSession> startHosting(StreamProfile profile) async =>
      throw StateError('Захват недоступен');

  @override
  Future<void> close() => deviceEvents.close();
}

void main() {
  group('$DesktopSessionController', () {
    final invitation = PairingInvitation.create(
      address: '127.0.0.1',
      port: 41000,
    ).code;
    late _Platform platform;
    late DesktopSessionController controller;

    setUp(() {
      platform = _Platform();
      controller = DesktopSessionController(
        platform: platform,
        fullscreen: (_) async {},
      );
    });

    tearDown(() async {
      await controller.shutdown();
      controller.dispose();
    });

    test('Не обращается к платформе при некорректном приглашении', () async {
      await controller.connect('ошибка');

      expect(platform.entered.isCompleted, isFalse);
      expect(controller.statusMessage, isNotNull);
    });

    test(
      'Подключение даёт доступ к состоянию экрана и передаёт ввод',
      () async {
        final session = _Client();
        platform.connection.complete(session);

        await controller.connect(invitation);
        controller.pointerMove(0.25, 0.8);

        expect(controller.isConnected, isTrue);
        expect(session.inputs, ['[0,0.25,0.8]']);
      },
    );

    test(
      'Отключение во время подключения освобождает поздно созданный сеанс',
      () async {
        final session = _Client();
        final connecting = controller.connect(invitation);
        await Future.any([platform.entered.future, connecting]);

        final disconnecting = controller.disconnect();
        platform.connection.complete(session);
        await Future.wait([connecting, disconnecting]);

        expect(controller.isConnected, isFalse);
        expect(session.closed, isTrue);
        expect(session.inputs, ['[4]']);
      },
    );

    test('Сообщает об ошибке запуска хоста и сохраняет возможность повторного действия', () async {
      await controller.startHosting(width: 1920, height: 1080, fps: 30);

      expect(controller.hostInvitation, isNull);
      expect(controller.statusMessage, isNotNull);
    });

    test('Клиентская платформа допускает просмотр без разрешения на входящие сеансы', () async {
      platform.hostAvailable = false;

      await controller.startHosting(width: 1920, height: 1080, fps: 30);

      expect(controller.hostInvitation, isNull);
      expect(
        controller.statusMessage,
        'На этой платформе доступен просмотр удалённого рабочего стола',
      );
    });
  });
}
