import 'dart:convert';
import 'dart:typed_data';

import 'package:stream_lan/stream_lan.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 8);

  group('$LanDirectory', () {
    test(
      'Объявление после переустановки заменяет идентификатор на том же IP',
      () {
        final directory = LanDirectory();
        const source = '192.168.1.12';
        const endpoint = '$source:4545';
        final original = base64UrlEncode(List.filled(16, 1)).substring(0, 22);
        final replacement = base64UrlEncode(List.filled(16, 2))
            .substring(0, 22);

        directory.observe(
          LanDirectory.announce('Кабинет', 4545, deviceId: original),
          source,
          now,
        );
        expect(directory.deviceIdFor(endpoint, now), original);

        directory.observe(
          LanDirectory.announce('Кабинет', 4545, deviceId: replacement),
          source,
          now,
        );
        expect(directory.deviceIdFor(endpoint, now), replacement);
      },
    );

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

    test('Отзыв сразу убирает только указанный порт отправителя', () {
      final directory = LanDirectory();
      for (final address in ['192.168.1.12', '192.168.1.13']) {
        directory.observe(LanDirectory.announce('Кабинет', 4545), address, now);
      }
      directory.observe(
        LanDirectory.announce('Резерв', 4546),
        '192.168.1.12',
        now,
      );

      directory.observe(LanDirectory.withdraw(4545), '192.168.1.12', now);

      expect(directory.visible(now), [
        (name: 'Кабинет', address: '192.168.1.13:4545'),
        (name: 'Резерв', address: '192.168.1.12:4546'),
      ]);
    });

    test('Запоздалое объявление не отменяет отзыв', () {
      final directory = LanDirectory();
      const presence = '0101010101010101';
      const address = '192.168.1.12';
      final announcement = LanDirectory.announce(
        'Кабинет',
        4545,
        presence: presence,
      );
      directory.observe(announcement, address, now);
      directory.observe(
        LanDirectory.withdraw(4545, presence: presence),
        address,
        now,
      );

      final later = now.add(const Duration(milliseconds: 100));
      directory.observe(announcement, address, later);

      expect(directory.visible(later), isEmpty);
    });

    test('Новый запуск хоста сохраняется после запоздалого отзыва старого', () {
      final directory = LanDirectory();
      const oldPresence = '0101010101010101';
      const newPresence = '0202020202020202';
      const address = '192.168.1.12';
      final withdrawal = LanDirectory.withdraw(4545, presence: oldPresence);
      directory.observe(withdrawal, address, now);
      directory.observe(
        LanDirectory.announce('Кабинет', 4545, presence: newPresence),
        address,
        now,
      );

      final later = now.add(const Duration(milliseconds: 100));
      directory.observe(withdrawal, address, later);
      directory.observe(
        LanDirectory.announce('Старое имя', 4545, presence: oldPresence),
        address,
        later,
      );

      expect(directory.visible(later), [
        (name: 'Кабинет', address: '192.168.1.12:4545'),
      ]);
    });
  });
}
