import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:stream_core/stream_core.dart';

import 'lan_directory.dart';
import 'wake_on_lan.dart';

/// Interface and IPv4 address for LAN announcements and direct connections.
typedef LanInterface = ({NetworkInterface network, InternetAddress address});

/// Selects interfaces for local discovery and direct transport.
abstract final class LanInterfaces {
  /// Recognizes common tunnel and virtual interface names.
  static final _virtualInterface = RegExp(
    r'vpn|virtual|vethernet|wsl|docker|tunnel|wireguard|wintun|tailscale|zerotier|outline|^utun|^tun\d|^tap\d|^wg\d',
    caseSensitive: false,
  );

  /// Selects a local IPv4 address, preferring physical interfaces.
  static Future<LanInterface?> preferred() async {
    final candidates = [
      for (final network in await _ipv4Interfaces())
        for (final address in network.addresses)
          if (LocalIpv4.accepts(address.address, allowLoopback: false)) (network: network, address: address),
    ];
    candidates.sort((left, right) => _addressPriority(left).compareTo(_addressPriority(right)));
    return candidates.firstOrNull;
  }

  /// Checks whether the selected source belongs to a physical LAN interface.
  static Future<bool> isDirectSource(InternetAddress source) async {
    if (!LocalIpv4.accepts(source.address, allowLoopback: false)) return false;
    for (final network in await _ipv4Interfaces()) {
      if (!_virtualInterface.hasMatch(network.name) && network.addresses.any((address) => address.address == source.address)) {
        return true;
      }
    }
    return false;
  }

  /// Lists interfaces with IPv4 addresses.
  static Future<List<NetworkInterface>> _ipv4Interfaces() => NetworkInterface.list(type: InternetAddressType.IPv4, includeLinkLocal: true);

  /// Ranks physical LAN addresses ahead of virtual and link-local addresses.
  static int _addressPriority(LanInterface candidate) {
    if (candidate.address.isLinkLocal) return 2;
    return _virtualInterface.hasMatch(candidate.network.name) ? 1 : 0;
  }
}

/// Discovers hosts through announcements on the local network segment.
final class LanDiscovery {
  LanDiscovery._(this._receiver, this._fixedInterface) {
    _events = _receiver.listen(_onEvent, onError: _devices.addError);
    _heartbeat = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  /// UDP discovery port.
  static const _port = 37457;

  /// Multicast discovery group.
  static final _group = InternetAddress('239.255.84.71');

  /// Broadcast destination for local announcements.
  static final _broadcast = InternetAddress('255.255.255.255');

  /// Source of presence identifiers.
  static final _random = Random.secure();

  /// IP_BOUND_IF pins outgoing traffic to a macOS network interface.
  static const _darwinBoundInterface = 25;

  /// Socket receiving discovery announcements.
  final RawDatagramSocket _receiver;

  /// Optional interface selected by the user.
  final LanInterface? _fixedInterface;

  /// Interface associated with the current membership.
  LanInterface? _joinedInterface;

  /// Whether the receiver joined the discovery group.
  bool _joinedMulticast = false;

  /// Whether a network update is running.
  bool _refreshing = false;

  /// Pending departure announcement.
  Future<void>? _withdrawal;

  /// Visible hosts and recent departures.
  final _directory = LanDirectory();

  /// Publishes changes to the device list.
  final _devices = StreamController<List<LanDevice>>();

  /// Subscription to discovery socket events.
  late final StreamSubscription<RawSocketEvent> _events;

  /// Periodic refresh of the local presence.
  late final Timer _heartbeat;

  /// Current host presence advertised to peers.
  ({String address, int port, String presence, Uint8List packet})? _announcement;

  /// Whether the previous send failed.
  var _sendFailed = false;

  /// Whether discovery has stopped.
  var _closed = false;

  /// Snapshots of visible devices for one subscriber.
  Stream<List<LanDevice>> get devices => _devices.stream;

  /// Opens a shared listening port and dedicated outbound sockets.
  static Future<LanDiscovery> start({LanInterface? interface}) async {
    final receiver = await RawDatagramSocket.bind(InternetAddress.anyIPv4, _port, reuseAddress: true, reusePort: Platform.isMacOS);
    final discovery = LanDiscovery._(receiver, interface);
    discovery._refresh();
    return discovery;
  }

  /// Updates multicast membership after an interface change.
  void _updateMulticastMembership(LanInterface? interface) {
    final previous = _joinedInterface;
    if (_joinedMulticast && previous?.network.index == interface?.network.index && previous?.address == interface?.address) {
      return;
    }
    if (_joinedMulticast) {
      try {
        _receiver.leaveMulticast(_group, previous?.network);
      } on SocketException {
        // The OS may have dropped membership when the interface went offline.
      }
    }
    _joinedMulticast = false;
    _joinedInterface = interface;
    try {
      _receiver.joinMulticast(_group, interface?.network);
      _joinedMulticast = true;
    } on SocketException {
      // Broadcast remains available until the next multicast subscription attempt.
    }
  }

  /// Returns the advertised identity for a visible endpoint.
  String? deviceIdFor(String address) => _directory.deviceIdFor(address, DateTime.now());

  String? platformFor(String address) => _directory.platformFor(address, DateTime.now());

  /// Sends a single local wake packet. Delivery cannot confirm the host woke up.
  static Future<bool> wake(WakeOnLan target) async {
    final interface = await LanInterfaces.preferred();
    if (interface == null || LanInterfaces._virtualInterface.hasMatch(interface.network.name)) return false;
    return _sendTo(target.packet, interface, _broadcast, () => true, port: 9);
  }

  /// Announces a host at the supplied address.
  void advertise({required String name, required String address, required int port, String? deviceId}) {
    if (_closed) return;
    final previous = _announcement;
    final sameEndpoint = previous?.address == address && previous?.port == port;
    if (!sameEndpoint) stopAdvertising();
    final presence = sameEndpoint
        ? previous!.presence
        : List.generate(8, (_) => _random.nextInt(256)).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    _announcement = (
      address: address,
      port: port,
      presence: presence,
      packet: LanDirectory.announce(name, port, presence: presence, deviceId: deviceId, platform: Platform.operatingSystem),
    );
    _refresh();
  }

  /// Withdraws the current host announcement.
  void stopAdvertising() {
    final announcement = _announcement;
    if (announcement == null) return;
    _announcement = null;
    final now = DateTime.now();
    final packet = LanDirectory.withdraw(announcement.port, presence: announcement.presence);
    _directory.observe(packet, announcement.address, now);
    _withdrawal = _withdraw(packet);
    _publish(now);
  }

  /// Withdraws the announcement and closes all sockets.
  Future<void> close() async {
    if (_closed) return;
    stopAdvertising();
    _closed = true;
    _heartbeat.cancel();
    _receiver.close();
    await _withdrawal;
    await _events.cancel();
    // Shutdown can precede the first subscription.
    unawaited(_devices.close());
  }

  /// Processes incoming discovery packets.
  void _onEvent(RawSocketEvent event) {
    if (_closed || event != RawSocketEvent.read) return;
    final now = DateTime.now();
    for (var packet = _receiver.receive(); packet != null; packet = _receiver.receive()) {
      _directory.observe(packet.data, packet.address.address, now);
    }
    _publish(now);
  }

  /// Refreshes visible devices and the local announcement.
  void _refresh() {
    if (!_refreshing) unawaited(_refreshNetwork());
    _publish(DateTime.now());
  }

  /// Publishes the current device list.
  void _publish(DateTime now) {
    final announcement = _announcement;
    _devices.add(_directory.visible(now, ownAddress: announcement == null ? null : '${announcement.address}:${announcement.port}'));
  }

  /// Updates the selected interface and advertises the host.
  Future<void> _refreshNetwork() async {
    _refreshing = true;
    try {
      final interface = _fixedInterface ?? await LanInterfaces.preferred();
      if (_closed) return;
      _updateMulticastMembership(interface);
      final announcement = _announcement;
      if (announcement == null) return;
      bool isCurrent() => !_closed && identical(_announcement, announcement);
      final sent = await _send(announcement.packet, interface, isCurrent);
      if (isCurrent()) {
        if (!sent && !_sendFailed) {
          _devices.addError(const SocketException('Could not announce host availability'));
        }
        _sendFailed = !sent;
      }
    } on SocketException catch (error) {
      if (!_closed && !_sendFailed) _devices.addError(error);
      _sendFailed = true;
    } finally {
      _refreshing = false;
    }
  }

  /// Announces that the host is leaving the network.
  Future<void> _withdraw(Uint8List packet) async {
    // Broadcast may still work without multicast membership.
    final interface = _fixedInterface ?? _joinedInterface;
    await _send(packet, interface, () => true);
  }

  /// Sends a discovery packet to local peers.
  Future<bool> _send(Uint8List packet, LanInterface? interface, bool Function() isCurrent) async {
    final results = await Future.wait([_sendTo(packet, interface, _group, isCurrent), _sendTo(packet, interface, _broadcast, isCurrent)]);
    return results.contains(true);
  }

  /// Sends one datagram to the specified destination.
  static Future<bool> _sendTo(
    Uint8List packet,
    LanInterface? interface,
    InternetAddress destination,
    bool Function() isCurrent, {
    int port = _port,
  }) async {
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(interface?.address ?? InternetAddress.anyIPv4, 0);
      if (!isCurrent()) return false;
      if (Platform.isMacOS && interface != null) {
        socket.setRawOption(RawSocketOption.fromInt(RawSocketOption.levelIPv4, _darwinBoundInterface, interface.network.index));
      }
      if (destination == _group) {
        socket.multicastHops = 1;
        if (interface != null) {
          socket.setRawOption(
            RawSocketOption(RawSocketOption.levelIPv4, RawSocketOption.IPv4MulticastInterface, interface.address.rawAddress),
          );
        }
      } else {
        socket.broadcastEnabled = true;
      }
      // Asynchronous send failures may close the socket.
      // The next announcement can open fresh sockets.
      socket.readEventsEnabled = false;
      socket.writeEventsEnabled = false;
      socket.listen(null, onError: (Object _) {});
      return socket.send(packet, destination, port) == packet.length;
    } on SocketException {
      return false;
    } finally {
      socket?.close();
    }
  }
}
