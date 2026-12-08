import 'dart:convert';
import 'dart:typed_data';

import 'package:stream_lan/stream_lan.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 8);

  group('$LanDirectory', () {
    test('Показывает имя и адрес отправителя без ключа приглашения', () {
      final directory = LanDirectory();

      directory.observe(
        LanDirectory.announce('Кабинет', 4545),
        '192.168.1.12',
        now,
      );

      expect(directory.visible(now), [
        (name: 'Кабинет', address: '192.168.1.12:4545'),
      ]);
    });

    test('Отбрасывает пакеты с чужой версией протокола и неверными полями', () {
      final directory = LanDirectory();
      final packets = [
        'junk',
        '{"v":9,"name":"Wrong","port":11}',
        '{"v":1,"name":"Wrong","port":0}',
      ];

      for (final packet in packets) {
        directory.observe(
          Uint8List.fromList(utf8.encode(packet)),
          '192.168.1.12',
          now,
        );
      }

      expect(directory.visible(now), isEmpty);
    });

    test(
      'Обновляет объявление существующего адреса при повторном обнаружении',
      () {
        final directory = LanDirectory();
        directory.observe(
          LanDirectory.announce('Старое имя', 4545),
          '192.168.1.12',
          now,
        );

        directory.observe(
          LanDirectory.announce('Новое имя', 4545),
          '192.168.1.12',
          now.add(const Duration(seconds: 7)),
        );

        expect(directory.visible(now.add(const Duration(seconds: 10))), [
          (name: 'Новое имя', address: '192.168.1.12:4545'),
        ]);
      },
    );

    test('Убирает устройства, которые перестали объявляться', () {
      final directory = LanDirectory();
      directory.observe(
        LanDirectory.announce('Кабинет', 4545),
        '192.168.1.12',
        now,
      );

      final devices = directory.visible(now.add(const Duration(seconds: 10)));

      expect(devices, isEmpty);
    });
  });
}
