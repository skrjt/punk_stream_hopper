import 'package:stream_core/stream_core.dart';
import 'package:test/test.dart';

void main() {
  group('$PairingInvitation', () {
    group('$LocalIpv4', () {
      test('allows loopback for local pairing and excludes it from discovery', () {
        expect(LocalIpv4.accepts('127.0.0.1'), isTrue);
        expect(LocalIpv4.accepts('127.0.0.1', allowLoopback: false), isFalse);
      });

      test('recognizes private ranges and link-local addresses at their boundaries', () {
        for (final address in ['172.16.0.1', '172.31.255.254', '10.0.0.1', '192.168.0.1', '169.254.1.1']) {
          expect(LocalIpv4.accepts(address, allowLoopback: false), isTrue, reason: address);
        }
      });

      test('rejects public and noncanonical addresses', () {
        for (final address in ['172.15.255.255', '172.32.0.0', '192.168.01.1', '10.1.2.256', '10.1.2', '::1', '10.1.2.3 ']) {
          expect(LocalIpv4.accepts(address), isFalse, reason: address);
        }
      });
    });

    test('Restores address and port from an invitation', () {
      final invitation = PairingInvitation.create(address: '192.168.1.12', port: 52398);

      final copied = PairingInvitation.parse(' ${invitation.code} ');

      expect(copied.endpoint, Uri.parse('http://192.168.1.12:52398/connect'));
      expect(copied.endpoint.hasFragment, isFalse);
    });

    test('Rejects arbitrary URLs, public IPs and short secrets', () {
      for (final code in [
        'http://127.0.0.1:1234',
        'punk://192.168.1.12:1234#short',
        'punk://1.1.1.1:1234#AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
      ]) {
        expect(() => PairingInvitation.parse(code), throwsFormatException);
      }
    });

    test('Verifies the signature with a copied invitation', () {
      final invitation = PairingInvitation.create(address: '127.0.0.1', port: 52398);
      final copied = PairingInvitation.parse(invitation.code);
      final signature = copied.sign(role: 'offer', nonce: 'request-1', description: 'v=0');

      expect(invitation.verifies(signature: signature, role: 'offer', nonce: 'request-1', description: 'v=0'), isTrue);
    });

    test('Rejects modified WebRTC parameters, request and role', () {
      final invitation = PairingInvitation.create(address: '127.0.0.1', port: 52398);
      final signature = invitation.sign(role: 'offer', nonce: 'request-1', description: 'v=0');

      expect(invitation.verifies(signature: signature, role: 'offer', nonce: 'request-1', description: 'v=1'), isFalse);
      expect(invitation.verifies(signature: signature, role: 'offer', nonce: 'request-2', description: 'v=0'), isFalse);
      expect(invitation.verifies(signature: signature, role: 'answer', nonce: 'request-1', description: 'v=0'), isFalse);
    });

    test('Invitations for one address have independent keys', () {
      final first = PairingInvitation.create(address: '127.0.0.1', port: 52398);
      final second = PairingInvitation.create(address: '127.0.0.1', port: 52398);
      final signature = first.sign(role: 'offer', nonce: 'request-1', description: 'v=0');

      expect(second.verifies(signature: signature, role: 'offer', nonce: 'request-1', description: 'v=0'), isFalse);
    });
  });
}
