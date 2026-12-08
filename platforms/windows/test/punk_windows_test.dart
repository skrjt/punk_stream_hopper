import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_windows/punk_windows.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('punk_stream_hopper/windows');

  group('$WindowsDesktopControls', () {
    const controls = WindowsDesktopControls();
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
    });

    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('Передаёт нормализованные координаты указателя', () async {
      await controls.move(0.25, 0.5);

      expect(calls.single.method, 'move');
      expect(calls.single.arguments, {'x': 0.25, 'y': 0.5});
    });

    test('Передаёт позицию и код отпущенной кнопки', () async {
      await controls.button(2, false, 1, 0);

      expect(calls.single.method, 'button');
      expect(calls.single.arguments, {
        'button': 2,
        'pressed': false,
        'x': 1.0,
        'y': 0.0,
      });
    });

    test('Передаёт знак прокрутки по обеим осям', () async {
      await controls.scroll(-12.5, 25);

      expect(calls.single.method, 'scroll');
      expect(calls.single.arguments, {'dx': -12.5, 'dy': 25.0});
    });

    test('Передаёт физический код нажатой клавиши', () async {
      await controls.key(0x000700e4, true);

      expect(calls.single.method, 'key');
      expect(calls.single.arguments, {
        'usbHidUsage': 0x000700e4,
        'pressed': true,
      });
    });

    test('Отправляет освобождение ввода вслед за нажатием', () async {
      final pressed = controls.key(0x00070004, true);
      final released = controls.releaseAll();

      await Future.wait([pressed, released]);

      expect(calls.map((call) => call.method), ['key', 'releaseAll']);
      expect(calls.last.arguments, isNull);
    });

    test('Передаёт выход из полноэкранного режима', () async {
      await controls.setFullscreen(false);

      expect(calls.single.method, 'setFullscreen');
      expect(calls.single.arguments, {'enabled': false});
    });

    test(
      'Передаёт хранилище доверия в Windows для шифрования и чтения',
      () async {
        const scope = 'trust-state';
        final plaintext = Uint8List.fromList([1, 2, 3]);
        final ciphertext = Uint8List.fromList([100, 101, 102, 103]);
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return call.method == 'protectTrustState' ? ciphertext : plaintext;
        });

        expect(await controls.protectTrustState(scope, plaintext), ciphertext);
        expect(
          await controls.unprotectTrustState(scope, ciphertext),
          plaintext,
        );
        expect(calls.map((call) => call.method), [
          'protectTrustState',
          'unprotectTrustState',
        ]);
        expect(calls.map((call) => call.arguments), [
          {'scope': scope, 'data': plaintext},
          {'scope': scope, 'data': ciphertext},
        ]);
      },
    );

    test('Отклоняет пустой ответ от защиты хранилища доверия', () async {
      await expectLater(
        controls.protectTrustState('trust-state', Uint8List.fromList([1])),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'windows_trust_protection',
          ),
        ),
      );
    });

    test(
      'Закрепляет захваченный дисплей по имени, индексу и размеру',
      () async {
        const deviceName = r'\\.\DISPLAY2';

        await controls.pinInputTarget(
          deviceName: deviceName,
          sourceIndex: 1,
          width: 2560,
          height: 1440,
        );

        expect(calls.single.method, 'pinInputTarget');
        expect(calls.single.arguments, {
          'deviceName': deviceName,
          'sourceIndex': 1,
          'width': 2560,
          'height': 1440,
        });
      },
    );

    test('Отменяет привязку дисплея', () async {
      await controls.clearInputTarget();

      expect(calls.single.method, 'clearInputTarget');
      expect(calls.single.arguments, isNull);
    });

    test('Возвращает имя и физический размер основного дисплея', () async {
      const deviceName = r'\\.\DISPLAY2';
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return {
          'deviceName': deviceName,
          'width': 2560,
          'height': 1440,
          'sourceIndex': 1,
        };
      });

      final display = await controls.primaryDisplay();

      expect(calls.single.method, 'primaryDisplay');
      expect(display, (
        deviceName: deviceName,
        width: 2560,
        height: 1440,
        sourceIndex: 1,
      ));
    });

    test('Возвращает ошибку, полученную от Windows', () async {
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'windows_input');
      });

      await expectLater(
        controls.releaseAll(),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'windows_input',
          ),
        ),
      );
    });
  });
}
