import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/platform/linux_desktop_controls.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('$LinuxDesktopControls', () {
    const controls = LinuxDesktopControls();
    const channel = MethodChannel('punk_stream_hopper/linux');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('Translates physical HID keys into XKB codes and ignores unknown keys', () async {
      await controls.key(PhysicalKeyboardKey.keyA.usbHidUsage, true);
      await controls.key(PhysicalKeyboardKey.keyA.usbHidUsage, false);
      await controls.key(PhysicalKeyboardKey.shiftRight.usbHidUsage, true);
      await controls.key(0x700ff, true);
      await controls.releaseAll();
      expect(calls.map((call) => call.method), ['key', 'key', 'key', 'releaseAll']);
      expect(calls[0].arguments, {'code': 38, 'pressed': true});
      expect(calls[1].arguments, {'code': 38, 'pressed': false});
      expect(calls[2].arguments, {'code': 62, 'pressed': true});
    });

    test('Maps secondary and middle buttons while preserving position and scroll direction', () async {
      await controls.move(0.5, 0.75);
      await controls.button(2, true, 0.5, 0.75);
      await controls.button(4, false, 1, 0);
      await controls.button(3, false, 1, 0);
      await controls.scroll(-12, 19);
      expect(calls.map((call) => call.method), ['move', 'button', 'button', 'scroll']);
      expect(calls[0].arguments, {'x': 0.5, 'y': 0.75});
      expect(calls[1].arguments, {'button': 3, 'pressed': true, 'x': 0.5, 'y': 0.75});
      expect(calls[2].arguments, {'button': 2, 'pressed': false, 'x': 1.0, 'y': 0.0});
      expect(calls[3].arguments, {'dx': -12.0, 'dy': 19.0});
    });

    test('Changing window mode does not request hosting access', () async {
      await controls.setFullscreen(true);
      await controls.setFullscreen(false);
      expect(calls.map((call) => call.method), ['setFullscreen', 'setFullscreen']);
      expect(calls.map((call) => call.arguments), [true, false]);
    });

    test('Rejects an unusable capture size', () async {
      messenger.setMockMethodCallHandler(channel, (_) async => {'width': 0, 'height': 1080});
      await expectLater(controls.pinInputTarget(), throwsA(isA<PlatformException>()));
    });
  });
}
