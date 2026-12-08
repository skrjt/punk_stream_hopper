import 'package:flutter/services.dart';

/// Ввод в основной дисплей и полноэкранный режим окна приложения в Windows.
class WindowsDesktopControls {
  const WindowsDesktopControls();

  static const _channel = MethodChannel('punk_stream_hopper/windows');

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
}
