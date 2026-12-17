import 'dart:convert';
import 'dart:typed_data';

import 'package:stream_lan/stream_lan.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 8);

  group('$LanDirectory', () {
    test('A reinstalled host replaces its identity at the same IP', () {
      final directory = LanDirectory();
      const source = '192.168.1.12';
      const endpoint = '$source:4545';
      final original = base64UrlEncode(List.filled(16, 1)).substring(0, 22);
      final replacement = base64UrlEncode(List.filled(16, 2)).substring(0, 22);

      directory.observe(LanDirectory.announce('Study', 4545, deviceId: original), source, now);
      expect(directory.deviceIdFor(endpoint, now), original);

      directory.observe(LanDirectory.announce('Study', 4545, deviceId: replacement), source, now);
      expect(directory.deviceIdFor(endpoint, now), replacement);
    });

    test('Platform metadata follows the announcement and expires with it', () {
      final directory = LanDirectory();
      const host = '192.168.1.12';
      const endpoint = '$host:4545';
      for (final tag in ['windows', 'macos', 'linux', 'made-up', null]) {
        directory.observe(LanDirectory.announce('Desk', 4545, platform: tag), host, now);
        expect(directory.platformFor(endpoint, now), tag == 'made-up' ? isNull : tag);
      }
      directory.observe(LanDirectory.announce('Desk', 4545, platform: 'linux'), host, now);
      expect(directory.platformFor(endpoint, now.add(const Duration(seconds: 10))), isNull);
    });

    test('Shows sender name and address without the invitation key', () {
      final directory = LanDirectory();

      directory.observe(LanDirectory.announce('Study', 4545), '192.168.1.12', now);

      expect(directory.visible(now), [(name: 'Study', address: '192.168.1.12:4545')]);
    });

    test('Rejects incompatible protocol versions and malformed fields', () {
      final directory = LanDirectory();
      final packets = ['junk', '{"v":9,"name":"Wrong","port":11}', '{"v":1,"name":"Wrong","port":0}'];

      for (final packet in packets) {
        directory.observe(Uint8List.fromList(utf8.encode(packet)), '192.168.1.12', now);
      }

      expect(directory.visible(now), isEmpty);
    });

    test('Refreshes the announcement for a known address', () {
      final directory = LanDirectory();
      directory.observe(LanDirectory.announce('Previous name', 4545), '192.168.1.12', now);

      directory.observe(LanDirectory.announce('Updated name', 4545), '192.168.1.12', now.add(const Duration(seconds: 7)));

      expect(directory.visible(now.add(const Duration(seconds: 10))), [(name: 'Updated name', address: '192.168.1.12:4545')]);
    });

    test('Removes devices that stop announcing', () {
      final directory = LanDirectory();
      directory.observe(LanDirectory.announce('Study', 4545), '192.168.1.12', now);

      final devices = directory.visible(now.add(const Duration(seconds: 10)));

      expect(devices, isEmpty);
    });

    test('Withdrawal immediately removes only the specified sender port', () {
      final directory = LanDirectory();
      for (final address in ['192.168.1.12', '192.168.1.13']) {
        directory.observe(LanDirectory.announce('Study', 4545), address, now);
      }
      directory.observe(LanDirectory.announce('Backup', 4546), '192.168.1.12', now);

      directory.observe(LanDirectory.withdraw(4545), '192.168.1.12', now);

      expect(directory.visible(now), [(name: 'Backup', address: '192.168.1.12:4546'), (name: 'Study', address: '192.168.1.13:4545')]);
    });

    test('Late announcements cannot undo withdrawal', () {
      final directory = LanDirectory();
      const presence = '0101010101010101';
      const address = '192.168.1.12';
      final announcement = LanDirectory.announce('Study', 4545, presence: presence);
      directory.observe(announcement, address, now);
      directory.observe(LanDirectory.withdraw(4545, presence: presence), address, now);

      final later = now.add(const Duration(milliseconds: 100));
      directory.observe(announcement, address, later);

      expect(directory.visible(later), isEmpty);
    });

    test('Retains a restarted host after late withdrawal from its predecessor', () {
      final directory = LanDirectory();
      const oldPresence = '0101010101010101';
      const newPresence = '0202020202020202';
      const address = '192.168.1.12';
      final withdrawal = LanDirectory.withdraw(4545, presence: oldPresence);
      directory.observe(withdrawal, address, now);
      directory.observe(LanDirectory.announce('Study', 4545, presence: newPresence), address, now);

      final later = now.add(const Duration(milliseconds: 100));
      directory.observe(withdrawal, address, later);
      directory.observe(LanDirectory.announce('Previous name', 4545, presence: oldPresence), address, later);

      expect(directory.visible(later), [(name: 'Study', address: '192.168.1.12:4545')]);
    });
  });
}
