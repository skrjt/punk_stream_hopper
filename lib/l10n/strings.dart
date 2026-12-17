import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:stream_lan/stream_lan.dart';

import '../desktop/desktop_controller.dart';
import '../desktop/paired_device.dart';
import '../media/media_failure.dart';
import 'generated/app_localizations.dart';

/// Translations for the active application locale.
extension WorkspaceStrings on BuildContext {
  /// Resolves messages again when the language changes.
  AppLocalizations get strings => AppLocalizations.of(this);
}

/// Localized feedback for session events and known failure causes.
extension DesktopFeedback on DesktopStatus {
  /// Only an expired approval ends the dialog automatically on failure.
  bool get isApprovalTimeout => switch (error) {
    LanPairingException(status: HttpStatus.requestTimeout) => true,
    _ => false,
  };

  /// Keeps technical diagnostics and untrusted peer messages out of the UI.
  String describe(AppLocalizations strings) {
    final action = switch (event) {
      DesktopEvent.temporaryTrust => strings.temporaryTrust,
      DesktopEvent.viewerOnly => strings.viewerOnly,
      DesktopEvent.sourceLimit => strings.sourceLimit(limit!.width, limit!.height),
      DesktopEvent.startFailed => strings.startFailed,
      DesktopEvent.stopFailed => strings.stopFailed,
      DesktopEvent.connectFailed => strings.connectFailed,
      DesktopEvent.sessionFailed => strings.sessionFailed,
      DesktopEvent.fullscreenFailed => strings.fullscreenFailed,
      DesktopEvent.sessionEnded => strings.sessionEnded,
      DesktopEvent.discoveryFailed => strings.discoveryFailed,
      DesktopEvent.renewTrust => strings.renewTrust,
      DesktopEvent.forgetFailed => strings.forgetFailed,
      DesktopEvent.commandFailed => strings.commandFailed,
    };
    return switch (error) {
      PlatformException(code: 'macos_host_background_display') => strings.backgroundDisplay,
      WakeFailure.network => strings.wakeFailed,
      WakeFailure.timeout => strings.wakeTimeout,
      PlatformException(code: 'linux_host_x11') => strings.linuxX11,
      PlatformException(code: 'linux_host_display') => strings.linuxDisplay,
      PlatformException(code: 'linux_audio_server') => strings.linuxAudioServer,
      PlatformException(code: 'macos_host_screen_permission') => strings.screenPermission,
      PlatformException(code: 'macos_host_accessibility_permission') => strings.inputPermission,
      PlatformException(code: 'macos_host_display') => strings.macDisplay,
      PlatformException(code: 'macos_host_system') => strings.macVersion,
      SignalException(:final status) => switch (status) {
        SignalException.displayUnavailable => strings.backgroundDisplay,
        HttpStatus.forbidden => strings.invitationMismatch,
        HttpStatus.conflict => strings.invitationUsed,
        HttpStatus.notImplemented => strings.displayUnsupported,
        _ => strings.negotiationFailed(status),
      },
      LanPairingException(savedPairingRejected: true) => strings.renewTrust,
      LanPairingException(:final status) => switch (status) {
        HttpStatus.notFound => strings.updateHost,
        HttpStatus.conflict => strings.hostBusy,
        HttpStatus.forbidden => strings.denied,
        HttpStatus.requestTimeout => strings.approvalExpired,
        HttpStatus.serviceUnavailable => strings.notHosting,
        _ => strings.requestFailed(status),
      },
      MediaRouteException() => strings.invalidRoute,
      HighFrameRateException() => strings.highFrameRate,
      FormatException() when event == DesktopEvent.connectFailed => strings.invalidInvitation,
      UnsupportedError() => strings.unsupportedMode,
      TimeoutException() => strings.timeout(action),
      SocketException() when event != DesktopEvent.discoveryFailed => strings.checkNetwork(action),
      _ => action,
    };
  }
}
