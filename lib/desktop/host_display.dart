import 'package:stream_core/stream_core.dart';

/// Дисплей, с которого хост передаёт изображение.
enum HostDisplay {
  primary('Основной дисплей'),
  virtual('Отдельный виртуальный дисплей');

  const HostDisplay(this.label);

  final String label;
}

/// Хост с выбором источника при включении приёма.
abstract interface class DisplaySelectingHost implements HostGateway {
  Future<HostSession> startHostingOn(HostDisplay display);
}
