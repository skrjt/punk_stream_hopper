import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/platform/linux_trust_protection.dart';

void main() {
  group('$LinuxTrustProtection', () {
    test('Reopens the encrypted payload with the same keyring on a subsequent launch', () async {
      String? secret;
      Future<String?> keyring(String? value) async {
        if (value != null) {
          expect(secret, isNull);
          secret = value;
        }
        return secret;
      }

      final payload = Uint8List.fromList(List.generate(32, (index) => index));
      final first = LinuxTrustProtection(keyring: keyring).cipher;
      final encoded = await first.seal('scope', payload);
      expect(encoded, isNot(payload));
      final next = LinuxTrustProtection(keyring: keyring).cipher;
      expect(await next.open('scope', encoded), payload);
      await expectLater(next.open('wrong scope', encoded), throwsA(anything));
      encoded.last ^= 1;
      await expectLater(next.open('scope', encoded), throwsA(anything));
    });

    test('Never generates a replacement key while opening an existing file', () async {
      final cipher = LinuxTrustProtection(
        keyring: (value) async {
          expect(value, isNull);
          return null;
        },
      ).cipher;
      await expectLater(cipher.open('scope', Uint8List(48)), throwsA(isA<Exception>()));
    });
  });
}
