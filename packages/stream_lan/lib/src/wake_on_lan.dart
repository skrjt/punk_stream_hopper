import 'dart:typed_data';

/// One unicast hardware address for a local Wake-on-LAN request.
final class WakeOnLan {
  WakeOnLan._(this._bytes);

  /// Bytes of the target network adapter.
  final List<int> _bytes;

  /// A consistent address for display and local preferences.
  String get address => _bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(':').toUpperCase();

  /// Accepts six hexadecimal octets, optionally separated by colons or hyphens.
  static WakeOnLan? parse(String input) {
    final value = input.trim();
    if (value.length != 12 && value.length != 17) return null;
    final separator = value.length == 17 ? value[2] : '';
    if (separator.isNotEmpty && separator != ':' && separator != '-') return null;
    final hex = separator.isEmpty ? value : value.replaceAll(separator, '');
    if (!RegExp(r'^[0-9a-fA-F]{12}$').hasMatch(hex)) return null;
    final bytes = [for (var index = 0; index < 12; index += 2) int.parse(hex.substring(index, index + 2), radix: 16)];
    if (bytes.first.isOdd || bytes.every((byte) => byte == 0)) return null;
    final target = WakeOnLan._(bytes);
    return target.address.replaceAll(':', separator) == value.toUpperCase() ? target : null;
  }

  /// Six sync bytes followed by sixteen copies of the adapter address.
  Uint8List get packet => Uint8List.fromList([...List.filled(6, 0xff), for (var copy = 0; copy < 16; copy++) ..._bytes]);
}
