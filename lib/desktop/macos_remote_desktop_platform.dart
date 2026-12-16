import 'package:flutter/services.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';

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
        backgroundHost: (
          start: _controls.startBackgroundHosting,
          attach: () async {
            try {
              return await _controls.attachBackgroundDisplay();
            } on PlatformException {
              throw const SignalException(SignalException.displayUnavailable);
            }
          },
          stop: _controls.stopBackgroundHosting,
        ),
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
