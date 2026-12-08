import 'package:punk_macos/punk_macos.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';

import '../media/desktop_media.dart';
import 'host_display.dart';
import 'lan_desktop_platform.dart';

/// Реализация захвата и ввода на macOS.
final class MacOsRemoteDesktopPlatform
    extends LanDesktopPlatform<MediaDesktopClientSession>
    implements DisplaySelectingHost {
  MacOsRemoteDesktopPlatform({
    required this._controls,
    required super.discovery,
    super.trust,
  });

  final MacOsDesktopControls _controls;

  @override
  Future<HostSession> startHosting(StreamProfile profile) =>
      _start(profile, HostDisplay.primary);

  @override
  Future<HostSession> startHostingOn(HostDisplay display) =>
      _start(automaticStreamProfile, display);

  @override
  Future<HostSession> startDiscoverableHosting({
    required HostDisplay display,
    required Future<bool> Function(LanPairingRequest) approve,
    required void Function() onInvitationChanged,
  }) => _start(
    automaticStreamProfile,
    display,
    approve: approve,
    onInvitationChanged: onInvitationChanged,
  );

  Future<HostSession> _start(
    StreamProfile profile,
    HostDisplay display, {
    Future<bool> Function(LanPairingRequest)? approve,
    void Function()? onInvitationChanged,
  }) {
    final virtual = display == HostDisplay.virtual;
    return openHost(
      profile,
      prepare: () => _controls.prepareHosting(virtual: virtual),
      releaseDisplay: virtual ? _controls.releaseHostingDisplay : null,
      targetLost: virtual ? _controls.targetLost : null,
      pinTarget: virtual
          ? (requested) => _controls.pinInputTarget(
              pixels: (width: requested.width, height: requested.height),
            )
          : null,
      approve: approve,
      onInvitationChanged: onInvitationChanged,
    );
  }

  @override
  Future<ScreenCaptureSource> pinInputTarget(StreamProfile profile) =>
      _controls.pinInputTarget();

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
  MediaDesktopClientSession createClient(MediaClientSession session) =>
      MediaDesktopClientSession(session);
}
