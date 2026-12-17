import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:stream_core/stream_core.dart';

/// Presentation and input capabilities of a connected viewer.
abstract interface class DesktopClientSession implements ClientSession {
  /// Last known frame aspect ratio, or null before the first frame.
  ValueListenable<double?> get aspectRatioChanges;

  /// Creates a view of the native video surface.
  Widget buildSurface();

  /// Delivers an input command to the active session.
  void sendInput(RemoteInput input);
}

/// A viewer that can negotiate quality and share clipboard text.
abstract interface class StreamingSession implements DesktopClientSession {
  /// Most recent measurements, or null until statistics arrive.
  ValueListenable<StreamDiagnostics?> get streamDiagnostics;

  /// Desktop geometry requested at connection time.
  StreamDesktopSize? get requestedDesktopSize;

  /// Geometry reported by the host, when available.
  StreamDesktopSize? get actualDesktopSize;

  /// Negotiated video settings when the transport requires a reconnect to change them.
  StreamProfile? get fixedStreamProfile;

  /// Fits the requested quality to the negotiated desktop.
  StreamProfile encodingProfile(StreamProfile? quality);

  /// Returns the profile accepted by the host.
  Future<StreamProfile> updateStreamProfile(StreamProfile profile);

  /// Enables or suspends clipboard exchange for this session.
  void setClipboardSyncEnabled(bool enabled);
}
