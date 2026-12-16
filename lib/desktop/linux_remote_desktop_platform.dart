import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';

import '../media/desktop_media.dart';
import '../platform/linux_desktop_controls.dart';
import 'lan_desktop_platform.dart';

/// Linux viewer with hosting on single-monitor X11 desktops.
final class LinuxRemoteDesktopPlatform extends LanDesktopPlatform {
  LinuxRemoteDesktopPlatform({required this._controls, required super.discovery, super.trust, super.viewerDisplay})
    : super(
        prepare: _controls.prepareHosting,
        prepareMedia: _controls.checkAudioServer,
        routeSource: _controls.routeSource,
        inputTarget: (
          move: _controls.move,
          button: _controls.button,
          scroll: _controls.scroll,
          key: _controls.key,
          releaseAll: _controls.releaseAll,
        ),
      );

  /// Input and display binding for the active viewer.
  final LinuxDesktopControls _controls;

  @override
  Future<ScreenCaptureSource> pinInputTarget(StreamDesktopSize size, StreamDisplayMode displayMode, {required int refreshRate}) async {
    if (displayMode == StreamDisplayMode.extended || displayMode == StreamDisplayMode.virtualPrimary) {
      throw const SignalException(HttpStatus.notImplemented);
    }
    // The audio server may have stopped while waiting for a viewer.
    await _controls.checkAudioServer();
    await DesktopMedia.initialize();
    final sources = await desktopCapturer.getSources(types: [SourceType.Screen]);
    if (sources.length != 1 || sources.single.id.isEmpty) throw PlatformException(code: 'linux_host_display');
    final display = await _controls.pinInputTarget();
    return (sourceId: sources.single.id, width: display.width, height: display.height);
  }

  @override
  Future<void> clearInputTarget() => _controls.clearInputTarget();
}
