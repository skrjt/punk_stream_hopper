import 'dart:convert';

/// Команда ввода, передаваемая по каналу активного сеанса
sealed class RemoteInput {
  const RemoteInput();

  /// Читает одну команду в пределах диапазонов протокола
  static RemoteInput? decode(String payload) {
    if (payload.length > 128) return null;
    try {
      return switch (jsonDecode(payload)) {
        [0, final num x, final num y] when _coordinate(x) && _coordinate(y) =>
          MovePointer(x.toDouble(), y.toDouble()),
        [1, final int button, final bool pressed, final num x, final num y]
            when const {1, 2, 4, 8, 16}.contains(button) &&
                _coordinate(x) &&
                _coordinate(y) =>
          PointerButton(
            button: button,
            pressed: pressed,
            x: x.toDouble(),
            y: y.toDouble(),
          ),
        [2, final num dx, final num dy]
            when dx.abs() <= 3000 && dy.abs() <= 3000 =>
          ScrollInput(dx.toDouble(), dy.toDouble()),
        [3, final int usage, final bool pressed]
            when usage >= 0x00070004 && usage <= 0x000700ff =>
          KeyboardInput(usage, pressed: pressed),
        [4] => const ReleaseInput(),
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }

  static bool _coordinate(num value) => value >= 0 && value <= 1;

  /// Представление для канала данных
  String encode();
}

/// Движение указателя в нормализованных координатах экрана
final class MovePointer extends RemoteInput {
  const MovePointer(this.x, this.y);

  /// Горизонтальная координата от 0 до 1
  final double x;

  /// Вертикальная координата от 0 до 1
  final double y;

  @override
  String encode() => jsonEncode([0, x, y]);
}

/// Нажатие или отпускание кнопки указателя
final class PointerButton extends RemoteInput {
  const PointerButton({
    required this.button,
    required this.pressed,
    required this.x,
    required this.y,
  });

  /// Кнопка указателя в формате битовой маски
  final int button;

  /// Указывает состояние кнопки после события
  final bool pressed;

  /// Горизонтальная координата от 0 до 1
  final double x;

  /// Вертикальная координата от 0 до 1
  final double y;

  @override
  String encode() => jsonEncode([1, button, pressed, x, y]);
}

/// Прокрутка в логических пикселях
final class ScrollInput extends RemoteInput {
  const ScrollInput(this.dx, this.dy);

  /// Смещение по горизонтали
  final double dx;

  /// Смещение по вертикали
  final double dy;

  @override
  String encode() => jsonEncode([2, dx, dy]);
}

/// Изменение состояния физической клавиши по USB HID
final class KeyboardInput extends RemoteInput {
  const KeyboardInput(this.usage, {required this.pressed});

  /// Код страницы и назначения USB HID
  final int usage;

  /// Указывает состояние клавиши после события
  final bool pressed;

  @override
  String encode() => jsonEncode([3, usage, pressed]);
}

/// Освобождение клавиш и кнопок, зажатых удалённым сеансом
final class ReleaseInput extends RemoteInput {
  const ReleaseInput();

  @override
  String encode() => '[4]';
}
