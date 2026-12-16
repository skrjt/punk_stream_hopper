import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/desktop/viewer_display.dart';
import 'package:stream_core/stream_core.dart';

class _Dispatcher extends Fake implements PlatformDispatcher {
  _Dispatcher(this.displays);

  @override
  final List<Display> displays;
}

class _Screen extends Fake implements Display {
  @override
  Size get size => const Size(2560, 1440);
}

class _DetachedView extends Fake implements FlutterView {
  _DetachedView(List<Display> displays, {this.debug = false, this.physicalSize = const Size(1280, 720)})
    : platformDispatcher = _Dispatcher(displays);

  final bool debug;

  @override
  final PlatformDispatcher platformDispatcher;

  @override
  final Size physicalSize;

  @override
  Display get display {
    if (debug) throw AssertionError('missing display ID');
    return <int, Display>{}[42]!;
  }
}

void main() {
  test('uses the single remaining monitor when Flutter loses the display ID', () {
    for (final debug in [true, false]) {
      final view = _DetachedView([_Screen()], debug: debug);
      expect(ViewerDisplay.desktop(view), (width: 2560, height: 1440));
    }
  });

  test('uses window pixels when the monitor list is empty or ambiguous', () {
    for (final displays in [
      <Display>[],
      [_Screen(), _Screen()],
    ]) {
      expect(ViewerDisplay.desktop(_DetachedView(displays)), (width: 1280, height: 720));
    }
  });

  test('keeps the native monitor and handles an unsized window', () {
    final view = _DetachedView([], physicalSize: Size.zero);
    expect(ViewerDisplay.desktop(view, monitor: (width: 5120, height: 1440, refreshRate: 120)), (width: 5120, height: 1440));
    expect(ViewerDisplay.desktop(view), (width: automaticStreamProfile.width, height: automaticStreamProfile.height));
  });
}
