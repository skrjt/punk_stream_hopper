import 'package:flutter/services.dart';

/// Доступ к основному дисплею, разрешениям и вводу в macOS.
class MacOsDesktopControls {
  const MacOsDesktopControls();

  static const _channel = MethodChannel('punk_stream_hopper/macos');
  static const _targetEvents = EventChannel('punk_stream_hopper/macos/target');

  Future<String?> preferredHostDisplay() =>
      _channel.invokeMethod<String>('preferredHostDisplay');

  Future<void> rememberHostDisplay(String selection) => _channel
      .invokeMethod<void>('rememberHostDisplay', {'selection': selection});

  /// Шифрует состояние доверия ключом из локальной Связки ключей.
  Future<Uint8List> protectTrustState(String scope, Uint8List data) =>
      _transformTrustState('protectTrustState', scope, data);

  /// Расшифровывает и проверяет состояние доверия для данной установки.
  Future<Uint8List> unprotectTrustState(String scope, Uint8List data) =>
      _transformTrustState('unprotectTrustState', scope, data);

  Future<Uint8List> _transformTrustState(
    String method,
    String scope,
    Uint8List data,
  ) async {
    final result = await _channel.invokeMethod<Uint8List>(method, {
      'scope': scope,
      'data': data,
    });
    if (result == null) {
      throw PlatformException(
        code: 'macos_trust_state',
        message: 'macOS не вернула данные доверия.',
      );
    }
    return result;
  }

  /// Проверяет доступность хоста и запрашивает недостающие разрешения.
  Future<void> prepareHosting({bool virtual = false}) =>
      _channel.invokeMethod<void>('prepareHosting', {'virtual': virtual});

  /// Освобождает дисплей после остановки захвата и ввода.
  Future<void> releaseHostingDisplay() =>
      _channel.invokeMethod<void>('releaseHostingDisplay');

  /// Изменения, при которых нужно закрыть сеанс с привязанным дисплеем.
  Stream<void> get targetLost =>
      _targetEvents.receiveBroadcastStream().map<void>((_) {});

  /// Привязывает управление к дисплею ScreenCaptureKit.
  Future<({String sourceId, int width, int height})> pinInputTarget({
    ({int width, int height})? pixels,
  }) async {
    final result = await _channel.invokeMapMethod<String, Object?>(
      'pinInputTarget',
      pixels == null ? null : {'width': pixels.width, 'height': pixels.height},
    );
    if (result case {
      'sourceId': final String id,
      'width': final int width,
      'height': final int height,
    }) {
      return (sourceId: id, width: width, height: height);
    }
    throw const FormatException('macOS вернула неполные данные дисплея');
  }

  /// Освобождает удерживаемый ввод и сбрасывает привязку к дисплею.
  Future<void> clearInputTarget() =>
      _channel.invokeMethod<void>('clearInputTarget');

  /// Отпускает удерживаемые кнопки и клавиши в текущем сеансе.
  Future<void> releaseAll() => _channel.invokeMethod<void>('releaseAll');

  Future<void> move(double x, double y) =>
      _channel.invokeMethod<void>('move', {'x': x, 'y': y});

  Future<void> button(int button, bool pressed, double x, double y) =>
      _channel.invokeMethod<void>('button', {
        'button': button,
        'pressed': pressed,
        'x': x,
        'y': y,
      });

  Future<void> scroll(double dx, double dy) =>
      _channel.invokeMethod<void>('scroll', {'dx': dx, 'dy': dy});

  Future<void> key(int usage, bool pressed) =>
      _channel.invokeMethod<void>('key', {'usage': usage, 'pressed': pressed});

  Future<void> setFullscreen(bool enabled) =>
      _channel.invokeMethod<void>('setFullscreen', {'enabled': enabled});
}
