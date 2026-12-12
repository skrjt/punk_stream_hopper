import 'package:flutter/services.dart';

/// Доступ к основному дисплею, разрешениям и вводу в macOS.
class MacOsDesktopControls {
  const MacOsDesktopControls();

  static const _channel = MethodChannel('punk_stream_hopper/macos');
  static const _targetEvents = EventChannel('punk_stream_hopper/macos/target');
  static const _hevcEvents = EventChannel('punk_macos/native_hevc_frames');

  Stream<({Uint8List data, int timestampUs, bool keyFrame})>
  get nativeHevcFrames => _hevcEvents.receiveBroadcastStream().map(
    (event) => switch (event) {
      {
        'data': final Uint8List data,
        'timestampUs': final int timestampUs,
        'keyFrame': final bool keyFrame,
      } =>
        (data: data, timestampUs: timestampUs, keyFrame: keyFrame),
      _ => throw const FormatException('Некорректный кадр VideoToolbox'),
    },
  );

  Future<void> startNativeHevcCapture({
    required String sourceId,
    required int width,
    required int height,
    required int fps,
    required int bitrate,
  }) => _channel.invokeMethod<void>('startNativeHevcCapture', {
    'sourceId': sourceId,
    'width': width,
    'height': height,
    'fps': fps,
    'bitrate': bitrate,
  });

  Future<void> requestNativeHevcKeyframe() =>
      _channel.invokeMethod<void>('requestNativeHevcKeyframe');

  Future<void> stopNativeHevcCapture() =>
      _channel.invokeMethod<void>('stopNativeHevcCapture');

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
  Future<void> prepareHosting() =>
      _channel.invokeMethod<void>('prepareHosting');

  /// Освобождает дисплей после остановки захвата и ввода.
  Future<void> releaseHostingDisplay() =>
      _channel.invokeMethod<void>('releaseHostingDisplay');

  /// Изменения, при которых нужно закрыть сеанс с привязанным дисплеем.
  Stream<void> get targetLost =>
      _targetEvents.receiveBroadcastStream().map<void>((_) {});

  /// Привязывает управление к дисплею ScreenCaptureKit.
  Future<({String sourceId, int width, int height})> pinInputTarget({
    required int width,
    required int height,
    required bool primary,
    bool mirror = true,
    bool existing = false,
    int refreshRate = 60,
  }) async {
    final result = await _channel.invokeMapMethod<String, Object?>(
      'pinInputTarget',
      {
        'width': width,
        'height': height,
        'primary': primary,
        if (!mirror) 'mirror': false,
        if (existing) 'existing': true,
        if (refreshRate != 60) 'refreshRate': refreshRate,
      },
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
