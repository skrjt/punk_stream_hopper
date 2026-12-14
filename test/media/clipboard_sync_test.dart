import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/media/clipboard_sync.dart';

void main() {
  group('$ClipboardSync', () {
    const poll = Duration(milliseconds: 150);

    testWidgets('Forwards new clipboard text in both directions without echoing', (tester) async {
      String? viewerText = 'previous Windows value';
      String? hostText = 'previous Mac value';
      var writesOnViewer = 0;
      var writesOnHost = 0;
      late final ClipboardSync host;
      final viewer = ClipboardSync(
        readText: () async => viewerText,
        writeText: (text) async {
          viewerText = text;
          writesOnViewer++;
        },
        send: (message) async {
          host.receive(message);
          return true;
        },
      );
      host = ClipboardSync(
        readText: () async => hostText,
        writeText: (text) async {
          hostText = text;
          writesOnHost++;
        },
        send: (message) async {
          viewer.receive(message);
          return true;
        },
      );
      viewer.setViewerEnabled(true);
      await tester.pump(poll);
      expect(viewerText, 'previous Windows value');
      expect(hostText, 'previous Mac value');

      viewerText = 'Windows → Mac\nsecond line';
      await tester.pump(poll);
      expect(hostText, viewerText);

      hostText = 'Mac → Windows';
      await tester.pump(poll);
      await tester.pump(poll);
      expect(viewerText, 'Mac → Windows');
      expect(writesOnHost, 1);
      expect(writesOnViewer, 1);

      viewer.setViewerEnabled(false);
      await tester.pump(poll);
      viewerText = 'only on Windows';
      hostText = 'only on Mac';
      await tester.pump(poll);
      expect(viewerText, 'only on Windows');
      expect(hostText, 'only on Mac');

      viewer.setViewerEnabled(true);
      await tester.pump(poll);
      expect(viewerText, 'only on Windows');
      expect(hostText, 'only on Mac');
      hostText = 'after enabling';
      await tester.pump(poll);
      expect(viewerText, 'after enabling');

      viewer.close();
      host.close();
      viewerText = 'after disabling';
      await tester.pump(poll);
      expect(hostText, 'after enabling');
    });

    testWidgets('Waits for peer support before sending text', (tester) async {
      var local = 'initial';
      final sent = <String>[];
      final viewer = ClipboardSync(
        readText: () async => local,
        writeText: (_) async => fail('Unexpected clipboard write'),
        send: (message) async {
          sent.add(message);
          return true;
        },
      );
      viewer.setViewerEnabled(false);
      await tester.pump(poll);
      expect(sent, isEmpty);
      viewer.setViewerEnabled(true);
      await tester.pump(poll);
      local = 'copied later';
      await tester.pump(poll);
      expect(sent, ['hello']);
      viewer.close();
    });
  });
}
