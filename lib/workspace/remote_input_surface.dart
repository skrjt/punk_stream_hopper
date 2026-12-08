import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'desktop_controller.dart';

class RemoteInputSurface extends StatefulWidget {
  const RemoteInputSurface({required this.controller, super.key});

  final DesktopController controller;

  @override
  State<RemoteInputSurface> createState() => _RemoteInputSurfaceState();
}

class _RemoteInputSurfaceState extends State<RemoteInputSurface>
    with WidgetsBindingObserver {
  static const _buttons = [
    kPrimaryMouseButton,
    kSecondaryMouseButton,
    kMiddleMouseButton,
  ];

  final _focus = FocusNode(debugLabel: 'Удалённый рабочий стол');
  final _pressedKeys = <int>{};
  Offset _lastPosition = Offset.zero;
  int _pressedButtons = 0;
  int _suppressedButtons = 0;
  bool _isWindowActive = true;

  DesktopController get _controller => widget.controller;

  bool get _acceptsInput => _controller.isConnected && _isWindowActive;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isWindowActive = state == AppLifecycleState.resumed;
    if (!_isWindowActive) _releaseInput();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _releaseInput();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final aspectRatio = _controller.remoteAspectRatio;
    if (aspectRatio == null || !aspectRatio.isFinite || aspectRatio <= 0) {
      return const ColoredBox(
        color: Color(0xFF08070D),
        child: Center(child: Text('Ожидание изображения…')),
      );
    }

    return ColoredBox(
      color: const Color(0xFF08070D),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          if (size.isEmpty || !size.isFinite) return const SizedBox.shrink();

          final viewport = Offset.zero & size;
          final widthFits = size.width / aspectRatio <= size.height;
          final fitWidth = switch (_controller.streamPresentation) {
            StreamPresentation.contain => widthFits,
            StreamPresentation.cover => !widthFits,
          };
          final frameSize = fitWidth
              ? Size(size.width, size.width / aspectRatio)
              : Size(size.height * aspectRatio, size.height);
          final frame = Alignment.center.inscribe(frameSize, viewport);
          return _buildInputTarget(
            frame,
            frame.intersect(viewport),
            ClipRect(
              child: OverflowBox(
                minWidth: frame.width,
                maxWidth: frame.width,
                minHeight: frame.height,
                maxHeight: frame.height,
                child: _controller.buildSurface(),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildInputTarget(Rect frame, Rect visible, Widget surface) => Focus(
    focusNode: _focus,
    onFocusChange: (hasFocus) {
      if (!hasFocus) _releaseInput();
    },
    onKeyEvent: _handleKey,
    child: Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) {
        if (!_acceptsInput) return;
        if (visible.contains(event.localPosition)) {
          _suppressedButtons = 0;
          _focus.requestFocus();
        }
        _handlePointer(event, frame, visible);
      },
      onPointerHover: (event) => _handlePointer(event, frame, visible),
      onPointerMove: (event) => _handlePointer(event, frame, visible),
      onPointerUp: (event) => _handlePointer(event, frame, visible),
      onPointerCancel: (_) => _releaseInput(),
      onPointerSignal: (event) {
        if (!_acceptsInput ||
            event is! PointerScrollEvent ||
            !visible.contains(event.localPosition)) {
          return;
        }
        _controller.scroll(event.scrollDelta.dx, event.scrollDelta.dy);
      },
      child: surface,
    ),
  );

  void _handlePointer(PointerEvent event, Rect frame, Rect visible) {
    if (!_acceptsInput) return;
    if (!visible.contains(event.localPosition)) {
      _suppressedButtons = event.buttons;
      _updateButtons(0, _lastPosition);
      return;
    }
    final position = Offset(
      (event.localPosition.dx - frame.left) / frame.width,
      (event.localPosition.dy - frame.top) / frame.height,
    );
    _lastPosition = position;
    if (event is PointerHoverEvent || event is PointerMoveEvent) {
      _controller.pointerMove(position.dx, position.dy);
    }
    _suppressedButtons &= event.buttons;
    _updateButtons(event.buttons & ~_suppressedButtons, position);
  }

  void _updateButtons(int next, Offset position) {
    final changed = _pressedButtons ^ next;
    for (final button in _buttons) {
      if (changed & button != 0) {
        _controller.pointerButton(
          button,
          next & button != 0,
          position.dx,
          position.dy,
        );
      }
    }
    _pressedButtons =
        next &
        (kPrimaryMouseButton | kSecondaryMouseButton | kMiddleMouseButton);
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (!_acceptsInput ||
        _controller.isFullscreen &&
            event.logicalKey == LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }

    final keyboard = HardwareKeyboard.instance;
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.f12 &&
        keyboard.isControlPressed &&
        keyboard.isShiftPressed) {
      _releaseInput();
      _focus.unfocus();
      return KeyEventResult.handled;
    }

    final usage = event.physicalKey.usbHidUsage;
    if (event is KeyDownEvent && _pressedKeys.add(usage)) {
      _controller.key(usage, true);
    } else if (event is KeyRepeatEvent && _pressedKeys.contains(usage)) {
      _controller.key(usage, true);
    } else if (event is KeyUpEvent && _pressedKeys.remove(usage)) {
      _controller.key(usage, false);
    }
    return KeyEventResult.handled;
  }

  void _releaseInput() {
    if (_pressedButtons == 0 && _pressedKeys.isEmpty) return;
    _suppressedButtons |= _pressedButtons;
    _pressedButtons = 0;
    _pressedKeys.clear();
    _controller.releaseInput();
  }
}
