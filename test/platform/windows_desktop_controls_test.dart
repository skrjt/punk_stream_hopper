import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/platform/windows_desktop_controls.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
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

    test('Sends normalized pointer coordinates', () async {
      await controls.move(0.25, 0.5);

      expect(calls.single.method, 'move');
      expect(calls.single.arguments, {'x': 0.25, 'y': 0.5});
    });

    test('Sends position and released button code', () async {
      await controls.button(2, false, 1, 0);

      expect(calls.single.method, 'button');
      expect(calls.single.arguments, {'button': 2, 'pressed': false, 'x': 1.0, 'y': 0.0});
    });

    test('Preserves scroll direction on both axes', () async {
      await controls.scroll(-12.5, 25);

      expect(calls.single.method, 'scroll');
      expect(calls.single.arguments, {'dx': -12.5, 'dy': 25.0});
    });

    test('Sends the physical key code', () async {
      await controls.key(0x000700e4, true);

      expect(calls.single.method, 'key');
      expect(calls.single.arguments, {'usbHidUsage': 0x000700e4, 'pressed': true});
    });

    test('Releases input after a press', () async {
      final pressed = controls.key(0x00070004, true);
      final released = controls.releaseAll();

      await Future.wait([pressed, released]);

      expect(calls.map((call) => call.method), ['key', 'releaseAll']);
      expect(calls.last.arguments, isNull);
    });

    test('Requests exit from full screen', () async {
      await controls.setFullscreen(false);

      expect(calls.single.method, 'setFullscreen');
      expect(calls.single.arguments, {'enabled': false});
    });

    test('Delegates trust encryption and decryption to Windows', () async {
      const scope = 'trust-state';
      final plaintext = Uint8List.fromList([1, 2, 3]);
      final ciphertext = Uint8List.fromList([100, 101, 102, 103]);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'protectTrustState' ? ciphertext : plaintext;
      });

      expect(await controls.protectTrustState(scope, plaintext), ciphertext);
      expect(await controls.unprotectTrustState(scope, ciphertext), plaintext);
      expect(calls.map((call) => call.method), ['protectTrustState', 'unprotectTrustState']);
      expect(calls.map((call) => call.arguments), [
        {'scope': scope, 'data': plaintext},
        {'scope': scope, 'data': ciphertext},
      ]);
    });

    test('Rejects an empty response from trust protection', () async {
      await expectLater(
        controls.protectTrustState('trust-state', Uint8List.fromList([1])),
        throwsA(isA<PlatformException>().having((error) => error.code, 'code', 'windows_trust_protection')),
      );
    });

    test('Pins the captured display by name, index and dimensions', () async {
      const deviceName = r'\\.\DISPLAY2';

      await controls.pinInputTarget(deviceName: deviceName, sourceIndex: 1, width: 2560, height: 1440);

      expect(calls.single.method, 'pinInputTarget');
      expect(calls.single.arguments, {'deviceName': deviceName, 'sourceIndex': 1, 'width': 2560, 'height': 1440});
    });

    test('Unpins the display', () async {
      await controls.clearInputTarget();

      expect(calls.single.method, 'clearInputTarget');
      expect(calls.single.arguments, isNull);
    });

    test('Returns the primary display name and pixel dimensions', () async {
      const deviceName = r'\\.\DISPLAY2';
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return {'deviceName': deviceName, 'width': 2560, 'height': 1440, 'sourceIndex': 1};
      });

      final display = await controls.primaryDisplay();

      expect(calls.single.method, 'primaryDisplay');
      expect(display, (deviceName: deviceName, width: 2560, height: 1440, sourceIndex: 1));
    });

    test('Propagates Windows errors', () async {
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'windows_input');
      });

      await expectLater(controls.releaseAll(), throwsA(isA<PlatformException>().having((error) => error.code, 'code', 'windows_input')));
    });
  });
}
