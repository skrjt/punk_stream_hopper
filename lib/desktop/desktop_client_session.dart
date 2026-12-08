import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:stream_core/stream_core.dart';

/// Возможности подключённого клиента для представления рабочего стола
abstract interface class DesktopClientSession implements ClientSession {
  /// Последнее известное соотношение сторон кадра
  ValueListenable<double?> get aspectRatioChanges;

  /// Создаёт виджет нативной поверхности видеодорожки
  Widget buildSurface();

  /// Отправляет событие в активном сеансе
  void sendInput(RemoteInput input);
}
