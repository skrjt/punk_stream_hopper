import 'dart:io';

import 'package:punk_windows/punk_windows.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';

import '../media/desktop_media.dart';
import 'lan_desktop_platform.dart';

/// Реализация захвата и ввода на Windows.
final class WindowsRemoteDesktopPlatform
    extends LanDesktopPlatform<WindowsClientSession> {
  WindowsRemoteDesktopPlatform({
    required this._controls,
    required super.discovery,
    super.trust,
    super.viewerDisplay,
  });

  final WindowsDesktopControls _controls;

  @override
  Future<ScreenCaptureSource> pinInputTarget(
    StreamDesktopSize size,
    StreamDisplayMode displayMode, {
    required int refreshRate,
  }) async {
    if (displayMode == StreamDisplayMode.extended ||
        displayMode == StreamDisplayMode.virtualPrimary) {
      throw const SignalException(HttpStatus.notImplemented);
    }
    final display = await _controls.primaryDisplay();
    await _controls.pinInputTarget(
      deviceName: display.deviceName,
      sourceIndex: display.sourceIndex,
      width: display.width,
      height: display.height,
    );
    // На Windows libwebrtc использует индекс устройства из EnumDisplayDevicesW.
    return (
      sourceId: '${display.sourceIndex}',
      width: display.width,
      height: display.height,
    );
  }

  @override
  Future<void> applyInput(RemoteInput input) => switch (input) {
    MovePointer(:final x, :final y) => _controls.move(x, y),
    PointerButton(:final button, :final pressed, :final x, :final y) =>
      _controls.button(button, pressed, x, y),
    ScrollInput(:final dx, :final dy) => _controls.scroll(dx, dy),
    KeyboardInput(:final usage, :final pressed) => _controls.key(
      usage,
      pressed,
    ),
    ReleaseInput() => _controls.releaseAll(),
  };

  @override
  Future<void> clearInputTarget() async {
    try {
      await _controls.releaseAll();
    } finally {
      await _controls.clearInputTarget();
    }
  }

  @override
  WindowsClientSession createClient(
    MediaClientSession session,
    StreamDesktopSize? desktopSize,
  ) => WindowsClientSession(session, desktopSize);
}

/// Сеанс просмотра в Windows.
final class WindowsClientSession extends MediaDesktopClientSession {
  WindowsClientSession(super.media, [super.desktopSize]);
}
