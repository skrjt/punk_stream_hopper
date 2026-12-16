import 'dart:ui';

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
