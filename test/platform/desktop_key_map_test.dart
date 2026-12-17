import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/platform/desktop_key_map.dart';
import 'package:stream_core/stream_core.dart';

void main() {
  group('$DesktopKeyMap', () {
    final hosts = [DesktopKeyMap.windows, DesktopKeyMap.macOS, DesktopKeyMap.linux];
    final viewers = [kWindowsToPhysicalKey, kMacOsToPhysicalKey, kLinuxToPhysicalKey];

    test('Keeps the modifier side through all nine viewer and host combinations', () {
      const modifiers = [
        [0x1d, 0x3b, 37], // Control
        [0x2a, 0x38, 50], // Shift
        [0x38, 0x3a, 64], // Alt / Option
        [0xe05b, 0x37, 133], // Win / Command / Super
        [0xe01d, 0x3e, 105],
        [0x36, 0x3c, 62],
        [0xe038, 0x3d, 108],
        [0xe05c, 0x36, 134],
      ];
      for (final (offset, codes) in modifiers.indexed) {
        for (final (viewer, keys) in viewers.indexed) {
          final key = keys[codes[viewer]]!;
          expect(key.usbHidUsage, 0x700e0 + offset);
          for (final pressed in [true, false]) {
            final payload = KeyboardInput(key.usbHidUsage, pressed: pressed).encode();
            final input = RemoteInput.decode(payload) as KeyboardInput;
            expect(input.pressed, pressed);
            expect(hosts.map((host) => host.codeFor(input.usage)), codes);
          }
        }
      }
    });

    test('Preserves editing, navigation, keypad and extended keys', () {
      final expected = {
        PhysicalKeyboardKey.keyA: [0x1e, 0, 38],
        PhysicalKeyboardKey.keyZ: [0x2c, 6, 52],
        PhysicalKeyboardKey.backspace: [0x0e, 0x33, 22],
        PhysicalKeyboardKey.delete: [0xe053, 0x75, 119],
        PhysicalKeyboardKey.insert: [0xe052, 0x72, 118],
        PhysicalKeyboardKey.home: [0xe047, 0x73, 110],
        PhysicalKeyboardKey.end: [0xe04f, 0x77, 115],
        PhysicalKeyboardKey.arrowRight: [0xe04d, 0x7c, 114],
        PhysicalKeyboardKey.enter: [0x1c, 0x24, 36],
        PhysicalKeyboardKey.numpadEnter: [0xe01c, 0x4c, 104],
        PhysicalKeyboardKey.numLock: [0xe045, 0x47, 77],
        PhysicalKeyboardKey.printScreen: [0xe037, 0x69, 107],
        PhysicalKeyboardKey.scrollLock: [0x46, 0x6b, 78],
        PhysicalKeyboardKey.pause: [0xe11d45, 0x71, 127],
        PhysicalKeyboardKey.contextMenu: [0xe05d, 0x6e, 135],
        PhysicalKeyboardKey.intlBackslash: [0x56, 0x0a, 94],
        PhysicalKeyboardKey.numpadComma: [0x7e, 0x5f, 129],
        PhysicalKeyboardKey.audioVolumeMute: [0xe020, 0x4a, 121],
      };
      for (final entry in expected.entries) {
        expect(hosts.map((host) => host.codeFor(entry.key.usbHidUsage)), entry.value, reason: entry.key.debugName);
      }
    });

    test('Keeps non-US and legacy Mac keypad aliases', () {
      for (final host in hosts) {
        expect(host.codeFor(0x70032), host.codeFor(PhysicalKeyboardKey.backslash.usbHidUsage));
      }
      expect(DesktopKeyMap.macOS.codeFor(0x7008c), 0x5f);
    });

    test('Does not reinterpret unsupported keys, power, or other usage pages', () {
      for (final host in hosts) {
        for (final usage in [0x700ff, 0xc0004, 0x100070004, PhysicalKeyboardKey.power.usbHidUsage, PhysicalKeyboardKey.fn.usbHidUsage]) {
          expect(host.codeFor(usage), isNull);
        }
      }
      expect(DesktopKeyMap.macOS.codeFor(PhysicalKeyboardKey.f24.usbHidUsage), isNull);
    });
  });
}
