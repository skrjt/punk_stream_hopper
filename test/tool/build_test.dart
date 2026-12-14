import 'package:flutter_test/flutter_test.dart';

import '../../tool/build.dart';

void main() {
  group('$DesktopBuild', () {
    group('Build target selection', () {
      test('Defaults to the current platform', () {
        expect(DesktopBuild.selectBuildTarget([], 'windows'), 'windows');
        expect(DesktopBuild.selectBuildTarget([], 'macos'), 'macos');
        expect(DesktopBuild.selectBuildTarget([], 'linux'), 'linux');
      });

      test('Accepts an explicit target matching the current system', () {
        expect(DesktopBuild.selectBuildTarget(['windows'], 'windows'), 'windows');
        expect(DesktopBuild.selectBuildTarget(['linux'], 'linux'), 'linux');
      });

      test('Rejects macOS and Linux builds on Windows', () {
        expect(() => DesktopBuild.selectBuildTarget(['macos'], 'windows'), throwsStateError);
        expect(() => DesktopBuild.selectBuildTarget(['linux'], 'windows'), throwsStateError);
      });

      test('Rejects unsupported and ambiguous arguments', () {
        expect(() => DesktopBuild.selectBuildTarget(['all'], 'windows'), throwsFormatException);
        expect(() => DesktopBuild.selectBuildTarget(['windows', 'macos'], 'windows'), throwsFormatException);
      });
    });

    group('macOS signing', () {
      const development = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
      const distribution = 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB';
      const available =
          '''
  1) $development "Apple Development: Test (DEMO000001)"
  2) $distribution "Developer ID Application: Test (DEMO000001)"
     2 valid identities found
''';

      test('Selects the only available Apple identity', () {
        expect(DesktopBuild.selectMacSigningIdentity(available.split('\n')[0]), development);
        expect(DesktopBuild.selectMacSigningIdentity('0 valid identities found'), isNull);
      });

      test('Reuses a pinned identity among multiple candidates', () {
        expect(DesktopBuild.selectMacSigningIdentity(available, preferred: '${distribution.toLowerCase()}\n'), distribution);
      });

      test('Requests selection when multiple identities are available', () {
        expect(() => DesktopBuild.selectMacSigningIdentity(available), throwsStateError);
      });

      test('Stops the build if the pinned identity is missing', () {
        expect(() => DesktopBuild.selectMacSigningIdentity('0 valid identities found', preferred: development), throwsStateError);
      });
    });
  });
}
