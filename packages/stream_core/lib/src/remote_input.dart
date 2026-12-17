import 'dart:convert';

/// Input command for an active session.
sealed class RemoteInput {
  const RemoteInput();

  /// Decodes one command, rejecting values outside protocol bounds.
  static RemoteInput? decode(String payload) {
    if (payload.length > 128) return null;
    try {
      return switch (jsonDecode(payload)) {
        [0, final num x, final num y] when _coordinate(x) && _coordinate(y) => MovePointer(x.toDouble(), y.toDouble()),
        [1, final int button, final bool pressed, final num x, final num y]
            when const {1, 2, 4, 8, 16}.contains(button) && _coordinate(x) && _coordinate(y) =>
          PointerButton(button: button, pressed: pressed, x: x.toDouble(), y: y.toDouble()),
        [2, final num dx, final num dy] when dx.abs() <= 3000 && dy.abs() <= 3000 => ScrollInput(dx.toDouble(), dy.toDouble()),
        [3, final int usage, final bool pressed] when KeyboardInput.supports(usage) => KeyboardInput(usage, pressed: pressed),
        [4] => const ReleaseInput(),
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }

  /// Validates a normalized pointer coordinate.
  static bool _coordinate(num value) => value >= 0 && value <= 1;

  /// Wire representation for the data channel.
  String encode();
}

/// Pointer movement in normalized screen coordinates.
final class MovePointer extends RemoteInput {
  const MovePointer(this.x, this.y);

  /// Horizontal position from 0 to 1.
  final double x;

  /// Vertical position from 0 to 1.
  final double y;

  @override
  String encode() => jsonEncode([0, x, y]);
}

/// Mouse button transition at a normalized position.
final class PointerButton extends RemoteInput {
  const PointerButton({required this.button, required this.pressed, required this.x, required this.y});

  /// Flutter button bit mask.
  final int button;

  /// Whether the button is down after the event.
  final bool pressed;

  /// Horizontal position from 0 to 1.
  final double x;

  /// Vertical position from 0 to 1.
  final double y;

  @override
  String encode() => jsonEncode([1, button, pressed, x, y]);
}

/// Scroll displacement in logical pixels.
final class ScrollInput extends RemoteInput {
  const ScrollInput(this.dx, this.dy);

  /// Horizontal displacement.
  final double dx;

  /// Vertical displacement.
  final double dy;

  @override
  String encode() => jsonEncode([2, dx, dy]);
}

/// Physical key transition identified by USB HID usage.
final class KeyboardInput extends RemoteInput {
  const KeyboardInput(this.usage, {required this.pressed});

  /// Keyboard page only. Other HID pages require their own protocol support.
  static bool supports(int usage) => usage >= 0x00070004 && usage <= 0x000700ff;

  /// Combined usage page and key code.
  final int usage;

  /// Whether the key is down after the event.
  final bool pressed;

  @override
  String encode() => jsonEncode([3, usage, pressed]);
}

/// Releases all keys and buttons held by the remote session.
final class ReleaseInput extends RemoteInput {
  const ReleaseInput();

  @override
  String encode() => '[4]';
}
