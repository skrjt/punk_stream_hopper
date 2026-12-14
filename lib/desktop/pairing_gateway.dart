import 'package:stream_core/stream_core.dart';

import 'desktop_client_session.dart';

/// Additional viewer options supported by a host with pairing.
typedef ViewerOptions = ({
  StreamProfile? profile,
  StreamDesktopSize? desktopSize,
  StreamDisplayMode? displayMode,
  bool tcpOnly,
  bool lanOnly,
});

/// Discovery and pairing capabilities beyond a basic invitation.
abstract interface class PairingGateway {
  /// Whether paired identities will expire on exit.
  bool get hasTemporaryTrust;

  /// Whether the discovered identity has a saved key.
  bool isTrustedDiscovered(String endpoint);

  /// Opens an invitation directly or pairs first when confirmation is supplied.
  Future<DesktopClientSession> connectInvited(
    PairingInvitation invitation, {
    required ViewerOptions options,
    required void Function() onClosed,
    Future<bool> Function(String code)? confirm,
  });

  /// Pairs with a discovered host before opening the session.
  Future<DesktopClientSession> connectDiscovered(
    String endpoint, {
    required ViewerOptions options,
    required void Function() onClosed,
    required Future<bool> Function(String code) confirm,
  });
}

/// Hosts that advertise their current invitation and accept pairing requests.
abstract interface class DiscoverableHost implements HostGateway {
  /// Requests approval before granting access to an unfamiliar device.
  Future<HostSession> startDiscoverableHosting({
    required Future<bool> Function(PairingRequest) approve,
    required void Function() onInvitationChanged,
  });
}
