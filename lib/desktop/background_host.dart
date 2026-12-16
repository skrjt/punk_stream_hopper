import 'package:stream_core/stream_core.dart';

import '../media/desktop_media.dart';

/// Native operations for the already signed-in desktop. The LAN session owns
/// their lifetime, authorization and transport policy.
typedef BackgroundHostAdapter = ({
  Future<void> Function() start,
  Future<ScreenCaptureSource> Function() attach,
  Future<void> Function() stop,
});

/// Background availability exists only during a manually started host session.
abstract interface class BackgroundHostSession implements HostSession {
  /// Null on platforms without background hosting.
  bool? get backgroundHosting;

  /// Changes the local host mode while no viewer is attached.
  Future<void> setBackgroundHosting(bool enabled);
}

enum BackgroundHostFailure implements Exception { viewerConnected }
