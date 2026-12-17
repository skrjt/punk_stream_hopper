import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:stream_core/stream_core.dart';

import '../desktop/desktop_controller.dart';
import '../l10n/strings.dart';
import 'session_shortcut.dart';

/// Maps local input to the visible remote image.
class RemoteInputSurface extends StatefulWidget {
  const RemoteInputSurface({required this.controller, super.key});

  /// Destination for normalized input events.
  final DesktopController controller;

  @override
  State<RemoteInputSurface> createState() => _RemoteInputSurfaceState();
}

/// Tracks pressed input across focus and session changes.
class _RemoteInputSurfaceState extends State<RemoteInputSurface> with WidgetsBindingObserver {
  /// Supported Flutter pointer button masks.
  static const _buttons = [kPrimaryMouseButton, kSecondaryMouseButton, kMiddleMouseButton];

  /// Keyboard focus associated with the remote view.
  final _focus = FocusNode(debugLabel: 'Remote desktop');

  /// Physical keys currently held on the host.
  final _pressedKeys = <int>{};

  /// Native transitions for keys otherwise consumed by the local OS.
  StreamSubscription<KeyboardInput>? _systemKeys;

  /// Last normalized position available for button releases.
  Offset _lastPosition = Offset.zero;

  /// Buttons currently held on the host.
  int _pressedButtons = 0;

  /// Locally held buttons ignored until released.
  int _suppressedButtons = 0;

  /// Whether the local application can receive input.
  bool _isWindowActive = true;

  /// Current destination for remote commands.
  DesktopController get _controller => widget.controller;

  /// Whether the focused view may send input.
  bool get _acceptsInput => _controller.isConnected && _isWindowActive;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_controller.isFullscreen) _focus.requestFocus();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (active == _isWindowActive) return;
    setState(() => _isWindowActive = active);
    _updateKeyboardFocus(_focus.hasFocus);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _updateKeyboardFocus(false);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final aspectRatio = _controller.remoteAspectRatio;
    if (aspectRatio == null || !aspectRatio.isFinite || aspectRatio <= 0) {
      return ColoredBox(
        color: const Color(0xFF08070D),
        child: Center(child: Text(context.strings.waitingVideo)),
      );
    }

    return ColoredBox(
      color: const Color(0xFF08070D),
      child: Center(
        child: AspectRatio(
          aspectRatio: aspectRatio,
          child: LayoutBuilder(builder: (context, constraints) => _buildInputTarget(constraints.biggest, _controller.buildSurface())),
        ),
      ),
    );
  }

  /// Aligns the interactive region with the rendered video.
  Widget _buildInputTarget(Size size, Widget surface) => Focus(
    focusNode: _focus,
    onFocusChange: _updateKeyboardFocus,
    onKeyEvent: _handleKey,
    child: TapRegion(
      onTapOutside: (_) {
        if (_focus.hasFocus) Focus.of(context).requestFocus();
      },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          if (!_acceptsInput) return;
          _suppressedButtons = 0;
          _focus.requestFocus();
          _handlePointer(event, size);
        },
        onPointerHover: (event) => _handlePointer(event, size),
        onPointerMove: (event) => _handlePointer(event, size),
        onPointerUp: (event) => _handlePointer(event, size),
        onPointerCancel: (_) => _releaseInput(),
        onPointerSignal: (event) {
          if (!_acceptsInput || !_focus.hasFocus || event is! PointerScrollEvent) return;
          _controller.scroll(event.scrollDelta.dx, event.scrollDelta.dy);
        },
        child: Builder(
          builder: (context) {
            final hide = Focus.of(context).hasFocus && _acceptsInput && _controller.hideLocalCursor;
            return MouseRegion(cursor: hide ? SystemMouseCursors.none : MouseCursor.defer, child: surface);
          },
        ),
      ),
    ),
  );

  /// Converts local events to positions within the remote image.
  void _handlePointer(PointerEvent event, Size size) {
    if (!_acceptsInput || size.isEmpty) return;
    // The first click and its release can arrive before Flutter updates focus.
    if (!_focus.hasFocus && event is! PointerDownEvent && _pressedButtons == 0) return;
    if (!(Offset.zero & size).contains(event.localPosition)) {
      _suppressedButtons = event.buttons;
      _updateButtons(0, _lastPosition);
      return;
    }
    final position = Offset(event.localPosition.dx / size.width, event.localPosition.dy / size.height);
    _lastPosition = position;
    if (event is PointerHoverEvent || event is PointerMoveEvent) {
      _controller.pointerMove(position.dx, position.dy);
    }
    _suppressedButtons &= event.buttons;
    _updateButtons(event.buttons & ~_suppressedButtons, position);
  }

  /// Sends only button transitions since the previous event.
  void _updateButtons(int next, Offset position) {
    final changed = _pressedButtons ^ next;
    for (final button in _buttons) {
      if (changed & button != 0) {
        _controller.pointerButton(button, next & button != 0, position.dx, position.dy);
      }
    }
    _pressedButtons = next & (kPrimaryMouseButton | kSecondaryMouseButton | kMiddleMouseButton);
  }

  /// Local system shortcuts resume as soon as the viewer loses focus.
  void _updateKeyboardFocus(bool focused) {
    if (!focused || !_acceptsInput) {
      unawaited(_systemKeys?.cancel());
      _systemKeys = null;
      _releaseInput();
      return;
    }
    _systemKeys ??= _controller.systemKeys?.listen((input) {
      if (_acceptsInput && _focus.hasFocus) _transition(input.usage, input.pressed);
    });
  }

  /// Leaves local shortcuts to the session controls.
  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    final metaHeld =
        _pressedKeys.contains(PhysicalKeyboardKey.metaLeft.usbHidUsage) || _pressedKeys.contains(PhysicalKeyboardKey.metaRight.usbHidUsage);
    if (!_acceptsInput || (!metaHeld && SessionShortcut.match(event, fullscreen: _controller.isFullscreen) != null)) {
      return KeyEventResult.ignored;
    }

    final usage = event.physicalKey.usbHidUsage;
    // Flutter may synthesize a press during focus synchronization. Only a
    // physical press starts a remote key, but synthetic releases can clear it.
    if (event is KeyUpEvent || !event.synthesized) {
      _transition(usage, event is! KeyUpEvent, repeat: event is KeyRepeatEvent);
    }
    return KeyEventResult.handled;
  }

  /// Both input sources share one set of held physical keys.
  void _transition(int usage, bool pressed, {bool repeat = false}) {
    if (!KeyboardInput.supports(usage)) return;
    if (repeat) {
      if (_pressedKeys.contains(usage)) _controller.key(usage, true);
      return;
    }
    final changed = pressed ? _pressedKeys.add(usage) : _pressedKeys.remove(usage);
    if (changed) _controller.key(usage, pressed);
  }

  /// Clears remote input when local control ends.
  void _releaseInput() {
    if (_pressedButtons == 0 && _pressedKeys.isEmpty) return;
    _suppressedButtons |= _pressedButtons;
    _pressedButtons = 0;
    _pressedKeys.clear();
    _controller.releaseInput();
  }
}
