import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Одноразовое приглашение к прямому подключению
final class PairingInvitation {
  PairingInvitation._(this.endpoint, this._key);

  static const _secretLength = 32;
  static final _codePattern = RegExp(
    r'^punk://([0-9.]+):([0-9]{1,5})#([A-Za-z0-9_-]{43})$',
  );

  /// Адрес и порт для прямого обмена параметрами
  final Uri endpoint;

  final List<int> _key;

  /// Код для передачи другому участнику сеанса
  String get code =>
      'punk://${endpoint.authority}#${base64Url.encode(_key).substring(0, 43)}';

  /// Создаёт приглашение с криптографически случайным ключом
  static PairingInvitation create({
    required String address,
    required int port,
  }) {
    final endpoint = _endpoint(address, port);
    final random = Random.secure();
    return PairingInvitation._(
      endpoint,
      List.generate(_secretLength, (_) => random.nextInt(256)),
    );
  }

  /// Читает приглашение из строки, подготовленной хостом
  static PairingInvitation parse(String value) {
    final match = _codePattern.firstMatch(value.trim());
    if (match == null) {
      throw const FormatException(
        'Введите полное приглашение Punk Stream Hopper',
      );
    }
    final endpoint = _endpoint(match[1]!, int.parse(match[2]!));
    return PairingInvitation._(endpoint, base64Url.decode('${match[3]}='));
  }

  /// Подписывает версию протокола, роль, запрос и SDP
  String sign({
    required String role,
    required String nonce,
    required String description,
  }) {
    final data = utf8.encode(jsonEncode([1, role, nonce, description]));
    return Hmac(sha256, _key).convert(data).toString();
  }

  /// Проверяет подпись сообщения на границе сеанса
  bool verifies({
    required String signature,
    required String role,
    required String nonce,
    required String description,
  }) {
    final expected = sign(role: role, nonce: nonce, description: description);
    if (signature.length != expected.length) return false;
    var difference = 0;
    for (var index = 0; index < expected.length; index++) {
      difference |= signature.codeUnitAt(index) ^ expected.codeUnitAt(index);
    }
    return difference == 0;
  }

  static Uri _endpoint(String address, int port) {
    if (!_isLocalAddress(address) || port < 1 || port > 65535) {
      throw const FormatException(
        'Приглашение должно содержать локальный IPv4-адрес',
      );
    }
    return Uri(scheme: 'http', host: address, port: port, path: '/connect');
  }

  static bool _isLocalAddress(String address) {
    final groups = address.split('.');
    if (groups.length != 4) return false;
    final octets = <int>[];
    for (final group in groups) {
      final octet = int.tryParse(group);
      if (octet == null ||
          octet < 0 ||
          octet > 255 ||
          octet.toString() != group) {
        return false;
      }
      octets.add(octet);
    }
    return switch (octets) {
      [10 || 127, _, _, _] || [192, 168, _, _] || [169, 254, _, _] => true,
      [172, >= 16 && <= 31, _, _] => true,
      _ => false,
    };
  }
}
