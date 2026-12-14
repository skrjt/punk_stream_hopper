import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Single-use invitation to a direct session.
final class PairingInvitation {
  PairingInvitation._(this.endpoint, this._key);

  /// Required invitation secret length in bytes.
  static const _secretLength = 32;

  /// Accepted invitation code alphabet and length.
  static final _codePattern = RegExp(r'^punk://([0-9.]+):([0-9]{1,5})#([A-Za-z0-9_-]{43})$');

  /// Endpoint for direct session negotiation.
  final Uri endpoint;

  /// Secret authenticating the invitation.
  final List<int> _key;

  /// Invitation code to share with the other participant.
  String get code => 'punk://${endpoint.authority}#${base64Url.encode(_key).substring(0, 43)}';

  /// Creates an invitation with a cryptographically random key.
  static PairingInvitation create({required String address, required int port}) {
    final endpoint = _endpoint(address, port);
    final random = Random.secure();
    return PairingInvitation._(endpoint, List.generate(_secretLength, (_) => random.nextInt(256)));
  }

  /// Parses a complete invitation code and validates its local endpoint.
  static PairingInvitation parse(String value) {
    final match = _codePattern.firstMatch(value.trim());
    if (match == null) {
      throw const FormatException('Enter the complete PSH invitation');
    }
    final endpoint = _endpoint(match[1]!, int.parse(match[2]!));
    return PairingInvitation._(endpoint, base64Url.decode('${match[3]}='));
  }

  /// Authenticates the protocol version, role, nonce and description.
  String sign({required String role, required String nonce, required String description}) {
    final data = utf8.encode(jsonEncode([1, role, nonce, description]));
    return Hmac(sha256, _key).convert(data).toString();
  }

  /// Verifies the message signature before admitting a participant.
  bool verifies({required String signature, required String role, required String nonce, required String description}) {
    final expected = sign(role: role, nonce: nonce, description: description);
    if (signature.length != expected.length) return false;
    var difference = 0;
    for (var index = 0; index < expected.length; index++) {
      difference |= signature.codeUnitAt(index) ^ expected.codeUnitAt(index);
    }
    return difference == 0;
  }

  /// Host endpoint for the invitation.
  static Uri _endpoint(String address, int port) {
    if (!LocalIpv4.accepts(address) || port < 1 || port > 65535) {
      throw const FormatException('The invitation must contain a local IPv4 address');
    }
    return Uri(scheme: 'http', host: address, port: port, path: '/connect');
  }
}

/// Canonical IPv4 literals accepted by local connections.
abstract final class LocalIpv4 {
  /// Includes loopback only for connections that may stay on this machine.
  static bool accepts(String address, {bool allowLoopback = true}) {
    final groups = address.split('.');
    if (groups.length != 4) return false;
    final octets = <int>[];
    for (final group in groups) {
      final octet = int.tryParse(group);
      if (octet == null || octet < 0 || octet > 255 || octet.toString() != group) {
        return false;
      }
      octets.add(octet);
    }
    return switch (octets) {
      [127, _, _, _] => allowLoopback,
      [10, _, _, _] || [192, 168, _, _] || [169, 254, _, _] => true,
      [172, >= 16 && <= 31, _, _] => true,
      _ => false,
    };
  }
}
