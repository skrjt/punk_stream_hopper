import 'package:flutter/services.dart';
import 'package:stream_core/stream_core.dart';

/// Converts the shared keyboard usages into codes for one host OS.
///
/// Inverting the viewer maps preserves the side of Win/Command/Super and
/// Alt/Option, even when the viewer and host have different keyboard layouts.
final class DesktopKeyMap {
  DesktopKeyMap._(Map<int, PhysicalKeyboardKey> physicalKeys, {Map<int, int> overrides = const {}})
    : _codes = {
        for (final entry in physicalKeys.entries)
          if (KeyboardInput.supports(entry.value.usbHidUsage) && entry.value != PhysicalKeyboardKey.power)
            entry.value.usbHidUsage: entry.key,
        ...overrides,
      };

  /// Scan Set 1 with the E1 sequence used by the native Pause handler.
  static final windows = DesktopKeyMap._(kWindowsToPhysicalKey, overrides: {PhysicalKeyboardKey.pause.usbHidUsage: 0xe11d45});

  /// Apple keyboards place F13–F15 above the navigation keys.
  static final macOS = DesktopKeyMap._(
    kMacOsToPhysicalKey,
    overrides: {
      PhysicalKeyboardKey.printScreen.usbHidUsage: 0x69,
      PhysicalKeyboardKey.scrollLock.usbHidUsage: 0x6b,
      PhysicalKeyboardKey.pause.usbHidUsage: 0x71,
      PhysicalKeyboardKey.help.usbHidUsage: 0x72,
      PhysicalKeyboardKey.numpadClear.usbHidUsage: 0x47,
      0x0007008c: 0x5f, // Legacy JIS keypad comma usage.
    },
  );

  /// XTest accepts only X11 keycodes in the range 8–255.
  static final linux = DesktopKeyMap._({
    for (final entry in kLinuxToPhysicalKey.entries)
      if (entry.key >= 8 && entry.key <= 255) entry.key: entry.value,
  });

  /// Native codes indexed by the complete HID usage including its page.
  final Map<int, int> _codes;

  /// Returns null for a key without a physical equivalent on this host.
  int? codeFor(int usage) {
    // US backslash and the non-US hash key share a scan position.
    return _codes[usage == 0x00070032 ? PhysicalKeyboardKey.backslash.usbHidUsage : usage];
  }

  /// All native adapters accept the same transition after translation.
  Future<void> send(MethodChannel channel, int usage, bool pressed) async {
    final code = codeFor(usage);
    if (code != null) await channel.invokeMethod<void>('key', {'code': code, 'pressed': pressed});
  }
}
