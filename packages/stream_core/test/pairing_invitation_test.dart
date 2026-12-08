import 'package:stream_core/stream_core.dart';
import 'package:test/test.dart';

void main() {
  group('$PairingInvitation', () {
    test('Восстанавливает сетевой адрес и порт из кода', () {
      final invitation = PairingInvitation.create(
        address: '192.168.1.12',
        port: 52398,
      );

      final copied = PairingInvitation.parse(' ${invitation.code} ');

      expect(copied.endpoint, Uri.parse('http://192.168.1.12:52398/connect'));
      expect(copied.endpoint.hasFragment, isFalse);
    });

    test('Отклоняет произвольный URL, публичный IP и короткий секрет', () {
      for (final code in [
        'http://127.0.0.1:1234',
        'punk://192.168.1.12:1234#short',
        'punk://1.1.1.1:1234#AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
      ]) {
        expect(() => PairingInvitation.parse(code), throwsFormatException);
      }
    });

    test('Проверяет подпись с приглашением, скопированным клиентом', () {
      final invitation = PairingInvitation.create(
        address: '127.0.0.1',
        port: 52398,
      );
      final copied = PairingInvitation.parse(invitation.code);
      final signature = copied.sign(
        role: 'offer',
        nonce: 'request-1',
        description: 'v=0',
      );

      expect(
        invitation.verifies(
          signature: signature,
          role: 'offer',
          nonce: 'request-1',
          description: 'v=0',
        ),
        isTrue,
      );
    });

    test('Отклоняет подмену параметров WebRTC, запроса и роли', () {
      final invitation = PairingInvitation.create(
        address: '127.0.0.1',
        port: 52398,
      );
      final signature = invitation.sign(
        role: 'offer',
        nonce: 'request-1',
        description: 'v=0',
      );

      expect(
        invitation.verifies(
          signature: signature,
          role: 'offer',
          nonce: 'request-1',
          description: 'v=1',
        ),
        isFalse,
      );
      expect(
        invitation.verifies(
          signature: signature,
          role: 'offer',
          nonce: 'request-2',
          description: 'v=0',
        ),
        isFalse,
      );
      expect(
        invitation.verifies(
          signature: signature,
          role: 'answer',
          nonce: 'request-1',
          description: 'v=0',
        ),
        isFalse,
      );
    });

    test('Приглашения на один адрес имеют независимые ключи', () {
      final first = PairingInvitation.create(address: '127.0.0.1', port: 52398);
      final second = PairingInvitation.create(
        address: '127.0.0.1',
        port: 52398,
      );
      final signature = first.sign(
        role: 'offer',
        nonce: 'request-1',
        description: 'v=0',
      );

      expect(
        second.verifies(
          signature: signature,
          role: 'offer',
          nonce: 'request-1',
          description: 'v=0',
        ),
        isFalse,
      );
    });
  });
}
