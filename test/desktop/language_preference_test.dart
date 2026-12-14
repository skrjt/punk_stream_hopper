import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/desktop/language_preference.dart';

void main() {
  group('$LanguagePreference', () {
    test('Restores the last selection and lets the system choose after reset', () async {
      final directory = await Directory.systemTemp.createTemp('psh_language_');
      addTearDown(() => directory.delete(recursive: true));
      final file = File.fromUri(directory.uri.resolve('user/language'));
      final preference = LanguagePreference(file);
      expect(await preference.read(), isNull);
      await Future.wait([preference.save('en'), preference.save('ru')]);
      expect(await LanguagePreference(file).read(), 'ru');
      await preference.save(null);
      expect(await LanguagePreference(file).read(), isNull);
      await file.writeAsString('invalid');
      expect(await preference.read(), isNull);
    });

    test('Missing configuration storage does not prevent startup', () async {
      final preference = LanguagePreference(null);
      await preference.save('en');
      expect(await preference.read(), isNull);
    });
  });
}
