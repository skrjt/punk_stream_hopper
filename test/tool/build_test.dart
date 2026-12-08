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
}
