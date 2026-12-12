import 'dart:typed_data' show Int64List;

import 'package:flutter/services.dart';

/// Ввод, режим окна и защита локальных данных в Windows.
class WindowsDesktopControls {
  const WindowsDesktopControls();

  static const _channel = MethodChannel('punk_stream_hopper/windows');

  Future<int> createNativeHevcDecoder({
    required int width,
    required int height,
    required int fps,
  }) async {
    final textureId = await _channel.invokeMethod<int>(
      'createNativeHevcDecoder',
      {'width': width, 'height': height, 'fps': fps},
    );
    if (textureId == null || textureId < 0) {
      throw StateError('Windows не создала текстуру декодера HEVC');
    }
    return textureId;
  }

  Future<bool> pushNativeHevcFrame({
    required int textureId,
    required Uint8List data,
    required int timestampUs,
    required bool keyFrame,
    int? traceSequence,
  }) async =>
      await _channel.invokeMethod<bool>('pushNativeHevcFrame', {
        'textureId': textureId,
        'data': data,
        'timestampUs': timestampUs,
        'keyFrame': keyFrame,
        'traceSequence': ?traceSequence,
      }) ??
      false;

  Future<Int64List?> takeNativeHevcTrace(int textureId) => _channel
      .invokeMethod<Int64List>('takeNativeHevcTrace', {'textureId': textureId});

  Future<void> closeNativeHevcDecoder(int textureId) => _channel
      .invokeMethod<void>('closeNativeHevcDecoder', {'textureId': textureId});

  /// Перемещение указателя в координаты от 0 до 1.
  Future<void> move(double x, double y) =>
      _channel.invokeMethod<void>('move', {'x': x, 'y': y});

  /// Изменение состояния одной кнопки мыши по её маске Flutter.
  Future<void> button(int button, bool pressed, double x, double y) =>
      _channel.invokeMethod<void>('button', {
        'button': button,
        'pressed': pressed,
        'x': x,
        'y': y,
      });

  /// Прокрутка в логических пикселях Flutter.
  Future<void> scroll(double dx, double dy) =>
      _channel.invokeMethod<void>('scroll', {'dx': dx, 'dy': dy});

  /// Изменение состояния клавиши по её USB HID Usage.
  Future<void> key(int usbHidUsage, bool pressed) =>
      _channel.invokeMethod<void>('key', {
        'usbHidUsage': usbHidUsage,
        'pressed': pressed,
      });

  /// Отпускание клавиш и кнопок, зажатых через этот адаптер.
  Future<void> releaseAll() => _channel.invokeMethod<void>('releaseAll');

  /// Привязка ввода к текущему основному дисплею, выбранному для захвата.
  Future<void> pinInputTarget({
    required String deviceName,
    required int sourceIndex,
    required int width,
    required int height,
  }) => _channel.invokeMethod<void>('pinInputTarget', {
    'deviceName': deviceName,
    'sourceIndex': sourceIndex,
    'width': width,
    'height': height,
  });

  /// Отпускание удерживаемого ввода и отмена привязки дисплея.
  Future<void> clearInputTarget() =>
      _channel.invokeMethod<void>('clearInputTarget');

  /// Изменение режима окна приложения с восстановлением его расположения.
  Future<void> setFullscreen(bool enabled) =>
      _channel.invokeMethod<void>('setFullscreen', {'enabled': enabled});

  /// Шифрует состояние доверия для текущего пользователя Windows.
  Future<Uint8List> protectTrustState(String scope, Uint8List data) =>
      _transformTrustState('protectTrustState', scope, data);

  /// Расшифровывает состояние доверия из того же хранилища.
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
    if (result == null || result.isEmpty) {
      throw PlatformException(
        code: 'windows_trust_protection',
        message: 'Windows не вернула состояние хранилища доверия',
      );
    }
    return result;
  }

  /// Геометрия основного дисплея в физических пикселях и его индекс Win32.
  Future<({String deviceName, int width, int height, int sourceIndex})>
  primaryDisplay() async {
    final display = await _channel.invokeMapMethod<String, Object?>(
      'primaryDisplay',
    );
    if (display case {
      'deviceName': final String deviceName,
      'width': final int width,
      'height': final int height,
      'sourceIndex': final int sourceIndex,
    }) {
      return (
        deviceName: deviceName,
        width: width,
        height: height,
        sourceIndex: sourceIndex,
      );
    }
    throw const FormatException('Windows вернула неполные данные дисплея');
  }

  /// Текущий режим монитора, на котором находится окно клиента.
  Future<({int width, int height, int refreshRate})?> viewerDisplay() async {
    final display = await _channel.invokeMapMethod<String, Object?>(
      'viewerDisplay',
    );
    if (display
        case {
          'width': final int width,
          'height': final int height,
          'refreshRate': final int refreshRate,
        }
        when width > 0 && height > 0) {
      return (width: width, height: height, refreshRate: refreshRate);
    }
    return null;
  }
}
