import 'pairing_invitation.dart';
import 'stream_profile.dart';

export 'stream_profile.dart';

/// Device advertising an endpoint on the local network.
typedef DiscoveredPeer = ({String name, String address});

/// Host approval prompt. The socket supplies the address, the peer its name and OS.
typedef PairingRequest = ({String name, String? platform, String address, Future<void> ended});

/// Minimum platform capabilities for direct connections.
abstract interface class RemoteDesktopPlatform<T extends ClientSession> {
  /// Local device name for display.
  String get localName;

  /// Visible hosts without trust information.
  Stream<List<DiscoveredPeer>> get devices;

  /// Optional support for incoming sessions.
  ///
  /// Null on viewer-only platforms.
  HostGateway? get host;

  /// Opens a connection using a single-use invitation.
  Future<T> connect(PairingInvitation invitation, {required void Function() onClosed, StreamProfile? profile});

  /// Stops discovery and releases platform resources.
  Future<void> close();
}

/// Capability to accept a viewer and capture the local desktop.
abstract interface class HostGateway {
  /// Starts a host with the requested capture profile.
  Future<HostSession> startHosting(StreamProfile profile);
}

/// Ownership of an outgoing connection.
abstract interface class ClientSession {
  /// Closes the connection and releases its resources.
  Future<void> close();
}

/// Local broadcast and its current invitation.
abstract interface class HostSession {
  /// Invitation for initial access.
  PairingInvitation get invitation;

  /// Stops hosting and terminates the current session.
  Future<void> close();
}
