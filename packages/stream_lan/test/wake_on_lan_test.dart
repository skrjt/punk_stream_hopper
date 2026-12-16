import 'package:stream_lan/stream_lan.dart';
import 'package:test/test.dart';

void main() {
  group('$WakeOnLan', () {
    test('Encodes a single magic packet with 16 copies of the address', () {
      for (final input in [' 02:Ab:cd:00:11:ef ', '02-AB-CD-00-11-EF', '02abcd0011ef']) {
        final target = WakeOnLan.parse(input)!;
        expect(target.address, '02:AB:CD:00:11:EF');
        final bytes = target.packet;
        expect(bytes, hasLength(102));
        expect(bytes.take(6), List.filled(6, 255));
        for (var start = 6; start < bytes.length; start += 6) {
          expect(bytes.sublist(start, start + 6), [2, 171, 205, 0, 17, 239]);
        }
      }
    });

    test('Rejects malformed, zero, multicast and broadcast addresses', () {
      for (final input in [
        '',
        '192.168.1.1',
        '00:11:22:33:44',
        '00:11:22:33-44:55',
        '00:11:22:33:44:GG',
        '000000000000',
        '01:00:00:00:00:01',
        'FF:FF:FF:FF:FF:FF',
      ]) {
        expect(WakeOnLan.parse(input), isNull, reason: input);
      }
    });
  });
}
