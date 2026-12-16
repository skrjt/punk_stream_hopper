import 'package:flutter/services.dart';

/// macOS display, permission and input controls.
class MacOsDesktopControls {
  const MacOsDesktopControls();

  /// Channel for host system commands.
  static const _channel = MethodChannel('punk_stream_hopper/macos');

  /// Notifications of changes to the capture target.
  static const _targetEvents = EventChannel('punk_stream_hopper/macos/target');

  /// Events that invalidate the pinned display and require disconnection.
  Stream<void> get targetLost => _targetEvents.receiveBroadcastStream().map<void>((_) {});

  /// Encrypts trust state with a key held in the local Keychain.
  Future<Uint8List> protectTrustState(String scope, Uint8List data) => _transformTrustState('protectTrustState', scope, data);

  /// Authenticates and decrypts trust state for this installation.
  Future<Uint8List> unprotectTrustState(String scope, Uint8List data) => _transformTrustState('unprotectTrustState', scope, data);

  /// Protects or opens installation data in the requested scope.
  Future<Uint8List> _transformTrustState(String method, String scope, Uint8List data) async {
    final result = await _channel.invokeMethod<Uint8List>(method, {'scope': scope, 'data': data});
    if (result == null) {
      throw PlatformException(code: 'macos_trust_state', message: 'macOS returned no trust data.');
    }
    return result;
  }

  /// Checks hosting availability and requests missing permissions.
  Future<void> prepareHosting() => _channel.invokeMethod<void>('prepareHosting');

  /// Holds the user session awake and prepares its desktop before lock.
  Future<void> startBackgroundHosting() => _channel.invokeMethod<void>('startBackgroundHosting');

  /// Releases the session's display and power leases.
  Future<void> stopBackgroundHosting() => _channel.invokeMethod<void>('stopBackgroundHosting');

  /// Rechecks the desktop only after a verified offer.
  Future<({String sourceId, int width, int height})> attachBackgroundDisplay() => _display('attachBackgroundDisplay', null);

  /// Hardware address of the interface selected for hosting, when available.
  Future<String?> wakeAddress(String network) => _channel.invokeMethod<String>('wakeAddress', {'interface': network});

  /// Releases the display after capture and input stop.
  Future<void> releaseHostingDisplay() => _channel.invokeMethod<void>('releaseHostingDisplay');

  /// Pins input to a ScreenCaptureKit display.
  Future<({String sourceId, int width, int height})> pinInputTarget({
    required int width,
    required int height,
    required bool primary,
    bool mirror = true,
    bool existing = false,
    int refreshRate = 60,
  }) => _display('pinInputTarget', {
    'width': width,
    'height': height,
    'primary': primary,
    if (!mirror) 'mirror': false,
    if (existing) 'existing': true,
    if (refreshRate != 60) 'refreshRate': refreshRate,
  });

  Future<({String sourceId, int width, int height})> _display(String method, Map<String, Object>? arguments) async {
    final result = await _channel.invokeMapMethod<String, Object?>(method, arguments);
    if (result case {'sourceId': final String id, 'width': final int width, 'height': final int height}) {
      return (sourceId: id, width: width, height: height);
    }
    throw const FormatException('macOS returned incomplete display data');
  }

  /// Releases held input and clears the display binding.
  Future<void> clearInputTarget() => _channel.invokeMethod<void>('clearInputTarget');

  /// Releases all keys and buttons held by the current session.
  Future<void> releaseAll() => _channel.invokeMethod<void>('releaseAll');

  /// Moves the pointer on the controlled display.
  Future<void> move(double x, double y) => _channel.invokeMethod<void>('move', {'x': x, 'y': y});

  /// Applies a pointer button transition.
  Future<void> button(int button, bool pressed, double x, double y) =>
      _channel.invokeMethod<void>('button', {'button': button, 'pressed': pressed, 'x': x, 'y': y});

  /// Forwards scroll input to the host.
  Future<void> scroll(double dx, double dy) => _channel.invokeMethod<void>('scroll', {'dx': dx, 'dy': dy});

  /// Applies a keyboard transition.
  Future<void> key(int usage, bool pressed) => _channel.invokeMethod<void>('key', {'usage': usage, 'pressed': pressed});

  /// Sets the presentation mode of the application window.
  Future<void> setFullscreen(bool enabled) => _channel.invokeMethod<void>('setFullscreen', {'enabled': enabled});
}
