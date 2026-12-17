import 'dart:convert';

/// Validation shared by LAN pairing and persistent device trust.
abstract final class PeerIdentity {
  /// Only known OS tags can appear in discovery, approval and saved metadata.
  static String? platform(Object? value) => switch (value) {
    'windows' || 'macos' || 'linux' || 'android' || 'ios' || 'other' => value as String,
    _ => null,
  };

  /// Accepted device identifier format.
  static final _idPattern = RegExp(r'^[A-Za-z0-9_-]{22}$');

  /// Control characters forbidden in a display name.
  static final _controls = RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029\u202a-\u202e\u2066-\u2069]');

  /// A canonical 128-bit identifier without base64 padding.
  static bool isValidId(String value) {
    if (value.length != 22 || !_idPattern.hasMatch(value)) return false;
    return base64Url.encode(base64Url.decode('$value==')) == '$value==';
  }

  /// A visible name without control characters or surrounding whitespace.
  static bool isValidName(String name) => name.isNotEmpty && name == name.trim() && name.runes.length <= 64 && !_controls.hasMatch(name);

  /// A nonzero 32-byte trust key.
  static bool isValidKey(List<int> key) =>
      key.length == 32 && key.every((byte) => byte >= 0 && byte <= 255) && key.any((byte) => byte != 0);
}
