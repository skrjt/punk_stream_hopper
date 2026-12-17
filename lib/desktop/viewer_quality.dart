import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:stream_core/stream_core.dart';
import 'package:synchronized/synchronized.dart';

import 'desktop_client_session.dart';

/// Serializes quality changes for one viewer. Closing detaches measurements
/// and prevents late acknowledgements from reaching a subsequent session.
final class ViewerQuality {
  ViewerQuality(this._session, this._profile, {this.monitorFps, required this._onChanged}) {
    _session.streamDiagnostics.addListener(_observe);
  }

  /// Short focus changes should not restart the encoder.
  static const _backgroundDelay = Duration(milliseconds: 450);

  /// Display rate sampled at connection time, independent of resolution.
  final int? monitorFps;

  /// Target of all profile changes for this lifetime.
  final StreamingSession _session;

  /// Publishes a change to the requested or applied limits.
  final void Function() _onChanged;

  /// Only one profile acknowledgement can be pending on the control channel.
  final _operations = Lock();

  /// Tracks consecutive congestion and recovery samples.
  final _automatic = AutomaticStreamFrameRate();

  /// Manual selection, or null to follow network conditions.
  StreamProfile? _profile;

  /// Pending switch to background quality.
  Timer? _timer;

  /// Last acknowledged automatic frame rate limit.
  int? _appliedLimit;

  /// Whether statistics should affect quality.
  bool _active = true;

  /// Whether the current focus and user preference call for a lower profile.
  bool _reduce = false;

  /// A foreground profile must be restored after a background request.
  bool _backgroundRequested = false;

  /// A detached session must ignore all outstanding work.
  bool _closed = false;

  /// Last accepted manual selection, or null for automatic quality.
  StreamProfile? get profile => _profile;

  /// Whether the reduced profile has been requested and is still desired.
  bool get backgroundRequested => _reduce && _backgroundRequested;

  /// Negotiated Auto target before congestion control.
  int get automaticFps => _encoding(null).fps;

  /// Applied limit in automatic mode.
  int? get automaticLimit => _profile == null ? _desiredCeiling(_appliedLimit) : null;

  int _desiredCeiling(int? limit) => limit == null ? automaticFps : math.min(limit, automaticFps);

  /// Profile used by diagnostics after accounting for the viewer display.
  StreamProfile get target => _encoding(_profile);

  /// Keep Auto within the viewer's refresh rate on focus and network recovery.
  StreamProfile _encoding(StreamProfile? profile) {
    final encoding = _session.encodingProfile(profile);
    final rate = monitorFps;
    if (profile != null || rate == null || rate >= encoding.fps) return encoding;
    return (width: encoding.width, height: encoding.height, fps: rate);
  }

  /// Limit to apply on the next foreground update.
  int? get _desiredLimit => _profile == null ? _automatic.limit : null;

  /// Restores foreground quality immediately and delays background changes.
  void setFocus({required bool active, required bool reduceWhenUnfocused}) {
    if (_closed) return;
    _active = active;
    _reduce = !active && reduceWhenUnfocused;
    _timer?.cancel();
    _timer = null;
    if (_reduce) {
      _timer = Timer(_backgroundDelay, () => unawaited(_adjust()));
    } else {
      unawaited(_adjust());
    }
  }

  /// Commits a manual selection only after acknowledgement. Returns the
  /// applied resolution when the source could not satisfy the request.
  Future<StreamDesktopSize?> select(StreamProfile? profile) => _operations.synchronized(() async {
    if (_closed) return null;
    final encoding = _encoding(profile);
    final background = _reduce;
    if (background) _backgroundRequested = true;
    final applied = await _session.updateStreamProfile(background ? _background(encoding) : encoding);
    if (_closed) return null;
    _backgroundRequested = background;
    _profile = profile;
    _automatic.reset();
    _appliedLimit = null;
    if (background || profile == null || (applied.width >= encoding.width && applied.height >= encoding.height)) return null;
    return (width: applied.width, height: applied.height);
  });

  /// Stops reacting to focus changes and diagnostics.
  void close() {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    _session.streamDiagnostics.removeListener(_observe);
  }

  /// Ignores samples during manual and background operation.
  void _observe() {
    if (!_active || _profile != null || _backgroundRequested) return;
    final sample = _session.streamDiagnostics.value;
    if (sample != null && _automatic.observe(sample)) unawaited(_adjust());
  }

  /// Rechecks the latest target when earlier requests have completed.
  Future<void> _adjust() => _operations.synchronized(() async {
    if (_closed) return;
    final background = _reduce;
    final limit = _desiredLimit;
    if (background == _backgroundRequested && (background || limit == _appliedLimit)) return;
    final encoding = _encoding(_profile);
    final target = limit == null ? encoding : (width: encoding.width, height: encoding.height, fps: math.min(limit, encoding.fps));
    if (background) {
      _backgroundRequested = true;
      _onChanged();
    }
    try {
      await _session.updateStreamProfile(background ? _background(target) : target);
      if (background || _closed) return;
      _backgroundRequested = false;
      _appliedLimit = limit;
      _onChanged();
    } catch (error) {
      if (!background && !_closed) _automatic.reset(_appliedLimit);
      stderr.writeln('Automatic quality adjustment failed (${error.runtimeType})');
    }
  });

  /// Caps idle video at 720p and 15 FPS without changing its aspect ratio.
  static StreamProfile _background(StreamProfile encoding) => StreamGeometry.forDesktop(
    (width: 1280, height: 720, fps: math.min(15, encoding.fps)),
    (width: encoding.width, height: encoding.height),
  );
}
