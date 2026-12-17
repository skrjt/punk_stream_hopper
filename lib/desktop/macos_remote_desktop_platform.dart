import 'package:flutter/services.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';

import '../media/desktop_media.dart';
import '../platform/macos_desktop_controls.dart';
import 'lan_desktop_platform.dart';

/// Binds capture and input to the unmirrored virtual primary display.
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
        backgroundHost: (start: _controls.startBackgroundHosting, stop: _controls.stopBackgroundHosting),
      );

  /// Native display selection and input operations.
  final MacOsDesktopControls _controls;

  @override
  bool get supportsDirectVideo => true;

  @override
  Future<WakeOnLan?> wakeTarget(String network) async {
    try {
      return WakeOnLan.parse(await _controls.wakeAddress(network) ?? '');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<ScreenCaptureSource> pinInputTarget(StreamDesktopSize size, {required int refreshRate}) async {
    try {
      return await _controls.pinInputTarget(width: size.width, height: size.height, refreshRate: refreshRate);
    } on PlatformException catch (error) {
      // Preserve the unmirrored desktop if WindowServer rejects the fast mode.
      if (error.code == 'macos_host_virtual_display' && refreshRate > 60) {
        return pinInputTarget(size, refreshRate: refreshRate > 120 ? 120 : 60);
      }
      throw const SignalException(SignalException.displayUnavailable);
    }
  }

  @override
  Future<void> clearInputTarget() => _controls.clearInputTarget();
}
