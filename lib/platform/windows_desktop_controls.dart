import 'package:flutter/services.dart';
import 'package:stream_core/stream_core.dart';

import 'desktop_key_map.dart';

/// Windows input, window management and account-scoped storage protection.
class WindowsDesktopControls {
  const WindowsDesktopControls();

  /// Channel for Windows desktop commands.
  static const _channel = MethodChannel('punk_stream_hopper/windows');

  /// Subscribing routes the two Windows keys away from local shell shortcuts.
  Stream<KeyboardInput> get systemKeys =>
      const EventChannel('punk_stream_hopper/windows/system_keys').receiveBroadcastStream().map((event) {
        final [bool right, bool pressed] = event as List;
        final key = right ? PhysicalKeyboardKey.metaRight : PhysicalKeyboardKey.metaLeft;
        return KeyboardInput(key.usbHidUsage, pressed: pressed);
      });

  /// Moves the pointer in normalized screen coordinates from 0 to 1.
  Future<void> move(double x, double y) => _channel.invokeMethod<void>('move', {'x': x, 'y': y});

  /// Changes a single mouse button identified by its Flutter bit mask.
  Future<void> button(int button, bool pressed, double x, double y) =>
      _channel.invokeMethod<void>('button', {'button': button, 'pressed': pressed, 'x': x, 'y': y});

  /// Scrolls by a displacement in Flutter logical pixels.
  Future<void> scroll(double dx, double dy) => _channel.invokeMethod<void>('scroll', {'dx': dx, 'dy': dy});

  /// Changes the state of a physical key identified by its USB HID usage.
  Future<void> key(int usage, bool pressed) => DesktopKeyMap.windows.send(_channel, usage, pressed);

  /// Releases all keys and buttons held by this adapter.
  Future<void> releaseAll() => _channel.invokeMethod<void>('releaseAll');

  /// Pins input to the primary display selected for capture.
  Future<void> pinInputTarget({required String deviceName, required int sourceIndex, required int width, required int height}) => _channel
      .invokeMethod<void>('pinInputTarget', {'deviceName': deviceName, 'sourceIndex': sourceIndex, 'width': width, 'height': height});

  /// Releases held input and clears the display binding.
  Future<void> clearInputTarget() => _channel.invokeMethod<void>('clearInputTarget');

  /// Changes fullscreen mode while preserving the previous window placement.
  Future<void> setFullscreen(bool enabled) => _channel.invokeMethod<void>('setFullscreen', {'enabled': enabled});

  /// Encrypts trust data for the current Windows user.
  Future<Uint8List> protectTrustState(String scope, Uint8List data) => _transformTrustState('protectTrustState', scope, data);

  /// Decrypts trust data for the same installation and user.
  Future<Uint8List> unprotectTrustState(String scope, Uint8List data) => _transformTrustState('unprotectTrustState', scope, data);

  /// Protects or opens installation data for the current Windows user.
  Future<Uint8List> _transformTrustState(String method, String scope, Uint8List data) async {
    final result = await _channel.invokeMethod<Uint8List>(method, {'scope': scope, 'data': data});
    if (result == null || result.isEmpty) {
      throw PlatformException(code: 'windows_trust_protection', message: 'Windows returned no trust store state');
    }
    return result;
  }

  /// Primary display geometry in physical pixels and its Win32 index.
  Future<({String deviceName, int width, int height, int sourceIndex})> primaryDisplay() async {
    final display = await _channel.invokeMapMethod<String, Object?>('primaryDisplay');
    if (display case {
      'deviceName': final String deviceName,
      'width': final int width,
      'height': final int height,
      'sourceIndex': final int sourceIndex,
    }) {
      return (deviceName: deviceName, width: width, height: height, sourceIndex: sourceIndex);
    }
    throw const FormatException('Windows returned incomplete display data');
  }

  /// Current display mode of the monitor containing the viewer window.
  Future<({int width, int height, int refreshRate})?> viewerDisplay() async {
    final display = await _channel.invokeMapMethod<String, Object?>('viewerDisplay');
    if (display case {'width': final int width, 'height': final int height, 'refreshRate': final int refreshRate}
        when width > 0 && height > 0) {
      return (width: width, height: height, refreshRate: refreshRate);
    }
    return null;
  }
}
