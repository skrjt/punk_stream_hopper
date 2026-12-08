import 'package:flutter_test/flutter_test.dart';

import '../../tool/build.dart';

void main() {
  group('Выбор сборки', () {
    test('Выбирает платформу текущего компьютера по умолчанию', () {
      expect(selectBuildTarget([], 'windows'), 'windows');
      expect(selectBuildTarget([], 'macos'), 'macos');
    });

    test('Принимает явную цель, если она совпадает с текущей системой', () {
      expect(selectBuildTarget(['windows'], 'windows'), 'windows');
    });

    test('Отклоняет сборку macOS на Windows', () {
      expect(() => selectBuildTarget(['macos'], 'windows'), throwsStateError);
    });

    test('Отклоняет неподдерживаемые и неоднозначные аргументы', () {
      expect(
        () => selectBuildTarget(['all'], 'windows'),
        throwsFormatException,
      );
      expect(
        () => selectBuildTarget(['windows', 'macos'], 'windows'),
        throwsFormatException,
      );
    });
  });

  group('Подпись macOS', () {
    const development = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
    const distribution = 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB';
    const available =
        '''
  1) $development "Apple Development: Test (DEMO000001)"
  2) $distribution "Developer ID Application: Test (DEMO000001)"
     2 valid identities found
''';

    test('Выбирает единственный доступный сертификат Apple', () {
      expect(selectMacSigningIdentity(available.split('\n')[0]), development);
      expect(selectMacSigningIdentity('0 valid identities found'), isNull);
    });

    test('Повторно использует закреплённый сертификат при нескольких', () {
      expect(
        selectMacSigningIdentity(
          available,
          preferred: '${distribution.toLowerCase()}\n',
        ),
        distribution,
      );
    });

    test('Запрашивает выбор при неоднозначной подписи', () {
      expect(() => selectMacSigningIdentity(available), throwsStateError);
    });

    test('Отсутствие закреплённого сертификата останавливает сборку', () {
      expect(
        () => selectMacSigningIdentity(
          '0 valid identities found',
          preferred: development,
        ),
        throwsStateError,
      );
    });
  });
}
