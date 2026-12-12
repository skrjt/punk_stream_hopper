import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/media/clipboard_sync.dart';

void main() {
  const poll = Duration(milliseconds: 150);

  testWidgets('Передаёт новый текст в обе стороны без повторной пересылки', (
    tester,
  ) async {
    String? viewerText = 'старое на Windows';
    String? hostText = 'старое на Mac';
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
    expect(viewerText, 'старое на Windows');
    expect(hostText, 'старое на Mac');

    viewerText = 'Windows → Mac\nвторая строка';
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
    viewerText = 'только на Windows';
    hostText = 'только на Mac';
    await tester.pump(poll);
    expect(viewerText, 'только на Windows');
    expect(hostText, 'только на Mac');

    viewer.setViewerEnabled(true);
    await tester.pump(poll);
    expect(viewerText, 'только на Windows');
    expect(hostText, 'только на Mac');
    hostText = 'после включения';
    await tester.pump(poll);
    expect(viewerText, 'после включения');

    viewer.close();
    host.close();
    viewerText = 'после отключения';
    await tester.pump(poll);
    expect(hostText, 'после включения');
  });

  testWidgets('Не отправляет текст, пока партнёр не подтвердил поддержку', (
    tester,
  ) async {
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
}
