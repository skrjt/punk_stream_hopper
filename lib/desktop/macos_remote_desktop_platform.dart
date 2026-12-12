import 'package:punk_macos/punk_macos.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';

import '../media/desktop_media.dart';
import 'lan_desktop_platform.dart';

/// Реализация захвата и ввода на macOS.
final class MacOsRemoteDesktopPlatform
    extends LanDesktopPlatform<MediaDesktopClientSession> {
  MacOsRemoteDesktopPlatform({
    required this._controls,
    required super.discovery,
    super.trust,
    super.viewerDisplay,
  });

  final MacOsDesktopControls _controls;

  @override
  Future<HostSession> startHosting(StreamProfile profile) => _start(profile);

  @override
  Future<HostSession> startDiscoverableHosting({
    required Future<bool> Function(LanPairingRequest) approve,
    required void Function() onInvitationChanged,
  }) => _start(
    automaticStreamProfile,
    approve: approve,
    onInvitationChanged: onInvitationChanged,
  );

  Future<HostSession> _start(
    StreamProfile profile, {
    Future<bool> Function(LanPairingRequest)? approve,
    void Function()? onInvitationChanged,
  }) => openHost(
    profile,
    prepare: _controls.prepareHosting,
    releaseDisplay: _controls.releaseHostingDisplay,
    targetLost: _controls.targetLost,
    approve: approve,
    onInvitationChanged: onInvitationChanged,
  );

  @override
  Future<ScreenCaptureSource> pinInputTarget(
    StreamDesktopSize size,
    StreamDisplayMode displayMode, {
    required int refreshRate,
  }) => _controls.pinInputTarget(
    width: size.width,
    height: size.height,
    primary:
        displayMode == StreamDisplayMode.primary ||
        displayMode == StreamDisplayMode.virtualPrimary,
    mirror: displayMode != StreamDisplayMode.virtualPrimary,
    existing: displayMode == StreamDisplayMode.existing,
    refreshRate: refreshRate,
  );

  @override
  Future<void> applyInput(RemoteInput input) => switch (input) {
    MovePointer(:final x, :final y) => _controls.move(x, y),
    PointerButton(:final button, :final pressed, :final x, :final y) =>
      _controls.button(button, pressed, x, y),
    ScrollInput(:final dx, :final dy) => _controls.scroll(dx, dy),
    KeyboardInput(:final usage, :final pressed) => _controls.key(
      usage,
      pressed,
    ),
    ReleaseInput() => _controls.releaseAll(),
  };

  @override
  Future<void> clearInputTarget() => _controls.clearInputTarget();

  @override
  MediaDesktopClientSession createClient(
    MediaClientSession session,
    StreamDesktopSize? desktopSize,
  ) => MediaDesktopClientSession(session, desktopSize);
}
