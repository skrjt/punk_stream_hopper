import 'dart:convert';
import 'dart:typed_data';

/// Адрес видимого в сети хоста и его отображаемое имя
typedef LanDevice = ({String name, String address});

/// Список недавно видимых хостов на основе объявлений протокола
final class LanDirectory {
  static const _expiry = Duration(seconds: 8);
  static const _maxDevices = 128;
  static final _controlCharacters = RegExp(r'[\x00-\x1f\x7f]');

  final _observations = <String, ({LanDevice device, DateTime seen})>{};

  /// Записывает объявление хоста с подтверждённым сетевым адресом отправителя
  void observe(Uint8List packet, String sender, DateTime now) {
    if (packet.length > 1024) return;
    try {
      final message = jsonDecode(utf8.decode(packet));
      if (message
          case {
            'protocol': 'punk-stream',
            'v': 1,
            'name': final String name,
            'port': final int port,
          }
          when name.isNotEmpty &&
              name.length <= 64 &&
              !_controlCharacters.hasMatch(name) &&
              port > 0 &&
              port <= 65535) {
        final address = '$sender:$port';
        _observations.removeWhere(
          (_, observation) => now.difference(observation.seen) >= _expiry,
        );
        if (_observations.length < _maxDevices ||
            _observations.containsKey(address)) {
          _observations[address] = (
            device: (name: name, address: address),
            seen: now,
          );
        }
      }
    } on FormatException {
      // Общий сетевой порт может получать пакеты других приложений
    }
  }

  /// Возвращает список видимых устройств без устаревших объявлений
  List<LanDevice> visible(DateTime now, {String? ownAddress}) {
    _observations.removeWhere(
      (_, observation) => now.difference(observation.seen) >= _expiry,
    );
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

  /// Кодирует объявление хоста без выдачи приглашения в сеть
  static Uint8List announce(String name, int port) {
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
      }),
    );
  }
}
