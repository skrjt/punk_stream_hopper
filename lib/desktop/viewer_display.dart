import 'dart:ui';

import 'package:flutter/services.dart' show MissingPluginException, PlatformException;
import 'package:stream_core/stream_core.dart';

import 'desktop_controller.dart';

/// Resolves the local screen while the engine updates its monitor list.
abstract final class ViewerDisplay {
  /// FlutterView.display asserts in debug and force-unwraps the display ID
  /// in release. The view can outlive that ID during a monitor change.
  static Display? screen(FlutterView view) {
    try {
      return view.display;
    } on AssertionError {
      return view.platformDispatcher.displays.singleOrNull;
    } on TypeError {
      return view.platformDispatcher.displays.singleOrNull;
    }
  }

  /// Query the monitor containing the window, including after a monitor move.
  static Future<ViewerMonitor?> read(Future<ViewerMonitor?> Function()? native) async {
    try {
      return await native?.call();
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Keep non-preset rates such as 75 and 144 Hz. Some drivers report 0 or 1
  /// instead of a refresh rate while switching displays.
  static int refreshRate(FlutterView view, {ViewerMonitor? monitor}) {
    final native = monitor?.refreshRate;
    final flutter = screen(view)?.refreshRate;
    final rate = native != null && native > 1
        ? native
        : flutter != null && flutter.isFinite && flutter > 1
        ? flutter.round()
        : automaticStreamProfile.fps;
    return rate.clamp(1, maxStreamFrameRate);
  }

  /// Use the physical window size if the monitor is unknown or not ready.
  static Size size(FlutterView view) {
    final pixels = screen(view)?.size;
    return pixels != null && pixels.isFinite && !pixels.isEmpty ? pixels : view.physicalSize;
  }

  /// Prefer the native monitor without querying a potentially stale display ID.
  static StreamDesktopSize desktop(FlutterView view, {ViewerMonitor? monitor}) {
    final pixels = monitor == null ? size(view) : Size(monitor.width.toDouble(), monitor.height.toDouble());
    return StreamGeometry.viewerDesktop(width: pixels.width, height: pixels.height);
  }
}
