import 'package:flutter/services.dart';

/// GTK window and X11 desktop controls for a Linux session.
class LinuxDesktopControls {
  const LinuxDesktopControls();

  /// Desktop commands associated with the current Flutter window.
  static const _channel = MethodChannel('punk_stream_hopper/linux');

  /// Physical XKB codes indexed by keyboard HID usage.
  static final _keycodes = {
    for (final entry in kLinuxToPhysicalKey.entries)
      if (entry.key >= 8 && entry.key <= 255) entry.value.usbHidUsage: entry.key,
  };

  /// X button identifiers for individual Flutter pointer masks.
  static const _buttons = {1: 1, 2: 3, 4: 2, 8: 8, 16: 9};

  /// Current display mode of the monitor containing the viewer window.
  Future<({int width, int height, int refreshRate})?> viewerDisplay() async {
    final display = await _channel.invokeMapMethod<String, Object?>('viewerDisplay');
    if (display case {'width': final int width, 'height': final int height, 'refreshRate': final int refreshRate}
        when width > 0 && height > 0) {
      return (width: width, height: height, refreshRate: refreshRate);
    }
    return null;
  }

  /// Checks that the current session can capture and control one X11 desktop.
  Future<void> prepareHosting() => _channel.invokeMethod<void>('prepareHosting');

  /// Confirms that WebRTC can connect to the default PulseAudio server.
  Future<void> checkAudioServer() => _channel.invokeMethod<void>('checkAudioServer');

  /// Asks Linux which local IPv4 address would send datagrams to this host.
  Future<String?> routeSource(Uri endpoint) async {
    try {
      return await _channel.invokeMethod<String>('routeSource', {'host': endpoint.host, 'port': endpoint.port});
    } on PlatformException {
      return null;
    }
  }

  /// Binds input to the current desktop and returns physical pixel dimensions.
  Future<({int width, int height})> pinInputTarget() async {
    final size = await _channel.invokeMapMethod<String, int>('pinInputTarget');
    if (size case {'width': final int width, 'height': final int height} when width > 0 && height > 0) {
      return (width: width, height: height);
    }
    throw PlatformException(code: 'linux_host_display');
  }

  /// Releases held keys and buttons and invalidates the target.
  Future<void> clearInputTarget() => _channel.invokeMethod<void>('clearInputTarget');

  /// Sets the GTK window mode without requiring host access.
  Future<void> setFullscreen(bool enabled) => _channel.invokeMethod<void>('setFullscreen', enabled);

  /// Moves the pointer to normalized desktop coordinates.
  Future<void> move(double x, double y) => _channel.invokeMethod<void>('move', {'x': x, 'y': y});

  /// Changes a supported pointer button at its normalized position.
  Future<void> button(int mask, bool pressed, double x, double y) async {
    final button = _buttons[mask];
    if (button == null) return;
    await _channel.invokeMethod<void>('button', {'button': button, 'pressed': pressed, 'x': x, 'y': y});
  }

  /// Scrolls in Flutter logical pixels.
  Future<void> scroll(double dx, double dy) => _channel.invokeMethod<void>('scroll', {'dx': dx, 'dy': dy});

  /// Applies a physical key transition when X11 has a matching keycode.
  Future<void> key(int usage, bool pressed) async {
    final code = _keycodes[usage];
    if (code == null) return;
    await _channel.invokeMethod<void>('key', {'code': code, 'pressed': pressed});
  }

  /// Releases only the input held by this viewer.
  Future<void> releaseAll() => _channel.invokeMethod<void>('releaseAll');
}
