import 'dart:convert';
import 'dart:typed_data';

/// Адрес видимого в сети хоста и его отображаемое имя
typedef LanDevice = ({String name, String address});

/// Список недавно видимых хостов на основе объявлений протокола
final class LanDirectory {
  static const _expiry = Duration(seconds: 8);
  static const _maxDevices = 128;
  static final _controlCharacters = RegExp(r'[\x00-\x1f\x7f]');
  static final _presencePattern = RegExp(r'^[0-9a-f]{16}$');
  static final _devicePattern = RegExp(r'^[A-Za-z0-9_-]{22}$');

  final _observations =
      <
        String,
        ({LanDevice device, DateTime seen, String? presence, String? deviceId})
      >{};
  final _withdrawals = <(String, String?), DateTime>{};

  /// Записывает объявление хоста с подтверждённым сетевым адресом отправителя
  void observe(Uint8List packet, String sender, DateTime now) {
    if (packet.length > 1024) return;
    try {
      final message = jsonDecode(utf8.decode(packet));
      if (message
          case final Map<String, Object?> fields &&
              {'protocol': 'punk-stream', 'v': 1, 'port': final int port}
          when port > 0 && port <= 65535) {
        final presence = fields['presence'];
        if (presence != null &&
            (presence is! String || !_presencePattern.hasMatch(presence))) {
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
          if (_withdrawals.length >= _maxDevices &&
              !_withdrawals.containsKey(key)) {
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
                (_observations.length < _maxDevices ||
                    _observations.containsKey(address))) {
          _observations[address] = (
            device: (name: name, address: address),
            seen: now,
            presence: generation,
            deviceId: switch (fields['deviceId']) {
              final String id when _devicePattern.hasMatch(id) => id,
              _ => null,
            },
          );
        }
      }
    } on FormatException {
      // Общий сетевой порт может получать пакеты других приложений
    }
  }

  /// Идентификатор из объявления. Личность проверяется при сопряжении.
  String? deviceIdFor(String address, DateTime now) {
    _expire(now);
    return _observations[address]?.deviceId;
  }

  /// Возвращает список видимых устройств без устаревших объявлений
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

  void _expire(DateTime now) {
    _observations.removeWhere(
      (_, observation) => now.difference(observation.seen) >= _expiry,
    );
    _withdrawals.removeWhere((_, seen) => now.difference(seen) >= _expiry);
  }

  /// Кодирует объявление хоста без выдачи приглашения в сеть
  static Uint8List announce(
    String name,
    int port, {
    String? presence,
    String? deviceId,
  }) {
    final safeName = name.replaceAll(_controlCharacters, ' ').trim();
    final displayName = [
      for (final point in safeName.runes.take(32)) String.fromCharCode(point),
    ].join();
    return utf8.encode(
      jsonEncode({
        'protocol': 'punk-stream',
        'v': 1,
        'name': displayName.isEmpty ? 'Punk Stream Hopper' : displayName,
        'port': port,
        if (presence != null) 'presence': presence,
        if (deviceId != null) 'deviceId': deviceId,
      }),
    );
  }

  /// Кодирует отзыв объявления с тем же идентификатором запуска хоста.
  static Uint8List withdraw(int port, {String? presence}) => utf8.encode(
    jsonEncode({
      'protocol': 'punk-stream',
      'v': 1,
      'port': port,
      'withdraw': true,
      if (presence != null) 'presence': presence,
    }),
  );
}
