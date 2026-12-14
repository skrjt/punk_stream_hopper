import 'dart:io';

import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';

import '../media/desktop_media.dart';
import '../platform/windows_desktop_controls.dart';
import 'lan_desktop_platform.dart';

/// Binds capture and input to the primary Windows display.
final class WindowsRemoteDesktopPlatform extends LanDesktopPlatform {
  WindowsRemoteDesktopPlatform({required this._controls, required super.discovery, super.trust, super.viewerDisplay})
    : super(
        inputTarget: (
          move: _controls.move,
          button: _controls.button,
          scroll: _controls.scroll,
          key: _controls.key,
          releaseAll: _controls.releaseAll,
        ),
      );

  /// Native monitor enumeration, decoder probing and input operations.
  final WindowsDesktopControls _controls;

  @override
  Future<ScreenCaptureSource> pinInputTarget(StreamDesktopSize size, StreamDisplayMode displayMode, {required int refreshRate}) async {
    if (displayMode == StreamDisplayMode.extended || displayMode == StreamDisplayMode.virtualPrimary) {
      throw const SignalException(HttpStatus.notImplemented);
    }
    final display = await _controls.primaryDisplay();
    await _controls.pinInputTarget(
      deviceName: display.deviceName,
      sourceIndex: display.sourceIndex,
      width: display.width,
      height: display.height,
    );
    // On Windows libwebrtc identifies screens by their EnumDisplayDevicesW index.
    return (sourceId: '${display.sourceIndex}', width: display.width, height: display.height);
  }

  @override
  Future<void> clearInputTarget() async {
    try {
      await _controls.releaseAll();
    } finally {
      await _controls.clearInputTarget();
    }
  }
}

/// A Windows viewer uses the shared media session.
typedef WindowsClientSession = MediaDesktopClientSession;
