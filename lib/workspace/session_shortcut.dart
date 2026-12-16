import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Shortcuts reserved for local controls while viewing a desktop.
enum SessionShortcut {
  /// Returns to windowed mode without disconnecting.
  exitFullscreen(SingleActivator(LogicalKeyboardKey.escape, shift: true, includeRepeats: false)),

  /// Switches the statistics overlay without changing input focus.
  cycleStatistics(SingleActivator(LogicalKeyboardKey.f8, shift: true, includeRepeats: false));

  const SessionShortcut(this.activator);

  /// Binding used for both key handling and the settings hint.
  final SingleActivator activator;

  /// Only physical presses matching the exact modifiers trigger an action.
  static SessionShortcut? match(KeyEvent event, {required bool fullscreen}) {
    if (event.synthesized || event is! KeyDownEvent) return null;
    for (final shortcut in values) {
      if (shortcut == exitFullscreen && !fullscreen) continue;
      if (shortcut.activator.accepts(event, HardwareKeyboard.instance)) return shortcut;
    }
    return null;
  }
}
