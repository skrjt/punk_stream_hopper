import 'package:stream_core/stream_core.dart';

import '../media/desktop_media.dart';
import '../platform/macos_desktop_controls.dart';
import 'lan_desktop_platform.dart';

/// Binds capture and input to the selected macOS display.
final class MacOsRemoteDesktopPlatform extends LanDesktopPlatform {
  MacOsRemoteDesktopPlatform({required this._controls, required super.discovery, super.trust, super.viewerDisplay})
    : super(
        inputTarget: (
          move: _controls.move,
          button: _controls.button,
          scroll: _controls.scroll,
          key: _controls.key,
          releaseAll: _controls.releaseAll,
        ),
        prepare: _controls.prepareHosting,
        releaseDisplay: _controls.releaseHostingDisplay,
        targetLost: () => _controls.targetLost,
      );

  /// Native display selection and input operations.
  final MacOsDesktopControls _controls;

  @override
  Future<ScreenCaptureSource> pinInputTarget(StreamDesktopSize size, StreamDisplayMode displayMode, {required int refreshRate}) =>
      _controls.pinInputTarget(
        width: size.width,
        height: size.height,
        primary: displayMode == StreamDisplayMode.primary || displayMode == StreamDisplayMode.virtualPrimary,
        mirror: displayMode != StreamDisplayMode.virtualPrimary,
        existing: displayMode == StreamDisplayMode.existing,
        refreshRate: refreshRate,
      );

  @override
  Future<void> clearInputTarget() => _controls.clearInputTarget();
}
