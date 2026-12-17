import 'dart:convert';
import 'dart:typed_data';

import 'package:stream_core/stream_core.dart';

import 'peer_identity.dart';

/// Display name and network endpoint of a visible host.
typedef LanDevice = DiscoveredPeer;

/// Recently observed hosts in the local network segment.
final class LanDirectory {
  /// Lifetime of a host observation.
  static const _expiry = Duration(seconds: 8);

  /// Maximum number of visible endpoints.
  static const _maxDevices = 128;

  /// Characters excluded from display names.
  static final _controlCharacters = RegExp(r'[\x00-\x1f\x7f]');

  /// Accepted format of an announcement generation.
  static final _presencePattern = RegExp(r'^[0-9a-f]{16}$');

  /// Accepted format of a stable device identifier.
  static final _devicePattern = RegExp(r'^[A-Za-z0-9_-]{22}$');

  /// Most recent announcement for each endpoint.
  final _observations = <String, ({LanDevice device, DateTime seen, String? presence, String? deviceId, String? platform})>{};

  /// Recent departures that suppress delayed announcements.
  final _withdrawals = <(String, String?), DateTime>{};

  /// Records an announcement whose address matches the packet source.
  void observe(Uint8List packet, String sender, DateTime now) {
    if (packet.length > 1024) return;
    try {
      final message = jsonDecode(utf8.decode(packet));
      if (message case final Map<String, Object?> fields && {'protocol': 'punk-stream', 'v': 1, 'port': final int port}
          when port > 0 && port <= 65535) {
        final presence = fields['presence'];
        if (presence != null && (presence is! String || !_presencePattern.hasMatch(presence))) {
          return;
        }
        final address = '$sender:$port';
        final generation = presence as String?;
        final key = (address, generation);
        _expire(now);
        if (fields['withdraw'] == true) {
          if (_observations[address]?.presence == generation) {
            _observations.remove(address);
          }
          if (_withdrawals.length >= _maxDevices && !_withdrawals.containsKey(key)) {
            _withdrawals.remove(_withdrawals.keys.first);
          }
          _withdrawals[key] = now;
          return;
        }
        if (fields['name'] case final String name
            when name.isNotEmpty &&
                name.length <= 64 &&
                !_controlCharacters.hasMatch(name) &&
                !_withdrawals.containsKey(key) &&
                (_observations.length < _maxDevices || _observations.containsKey(address))) {
          _observations[address] = (
            device: (name: name, address: address),
            seen: now,
            presence: generation,
            platform: PeerIdentity.platform(fields['platform']),
            deviceId: switch (fields['deviceId']) {
              final String id when _devicePattern.hasMatch(id) => id,
              _ => null,
            },
          );
        }
      }
    } on FormatException {
      // Unrelated applications can send packets to this shared port.
    }
  }

  /// Display metadata only, never used for authorization.
  String? platformFor(String address, DateTime now) {
    _expire(now);
    return _observations[address]?.platform;
  }

  /// Advertised identifier. Pairing authenticates the identity.
  String? deviceIdFor(String address, DateTime now) {
    _expire(now);
    return _observations[address]?.deviceId;
  }

  /// Returns the visible devices after expiring stale entries.
  List<LanDevice> visible(DateTime now, {String? ownAddress}) {
    _expire(now);
    final devices = [
      for (final entry in _observations.entries)
        if (entry.key != ownAddress) entry.value.device,
    ];
    devices.sort((left, right) {
      final byName = left.name.compareTo(right.name);
      return byName != 0 ? byName : left.address.compareTo(right.address);
    });
    return List.unmodifiable(devices);
  }

  /// Removes stale observations and withdrawal records.
  void _expire(DateTime now) {
    _observations.removeWhere((_, observation) => now.difference(observation.seen) >= _expiry);
    _withdrawals.removeWhere((_, seen) => now.difference(seen) >= _expiry);
  }

  /// Encodes a public announcement without disclosing an invitation.
  static Uint8List announce(String name, int port, {String? presence, String? deviceId, String? platform}) {
    final safeName = name.replaceAll(_controlCharacters, ' ').trim();
    final displayName = [for (final point in safeName.runes.take(32)) String.fromCharCode(point)].join();
    return utf8.encode(
      jsonEncode({
        'protocol': 'punk-stream',
        'v': 1,
        'name': displayName.isEmpty ? 'Punk Stream Hopper' : displayName,
        'port': port,
        if (presence != null) 'presence': presence,
        if (deviceId != null) 'deviceId': deviceId,
        if (platform != null) 'platform': platform,
      }),
    );
  }

  /// Encodes a withdrawal for the same host instance.
  static Uint8List withdraw(int port, {String? presence}) => utf8.encode(
    jsonEncode({'protocol': 'punk-stream', 'v': 1, 'port': port, 'withdraw': true, if (presence != null) 'presence': presence}),
  );
}
