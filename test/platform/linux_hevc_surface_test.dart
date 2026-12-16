import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/platform/linux_hevc_surface.dart';

void main() {
  group('$LinuxHevcSurface', () {
    const channel = MethodChannel('punk_stream_hopper/linux/hevc_decoder');
    const surface = LinuxHevcSurface(textureId: 7);

    testWidgets('Sends the visible bounds in physical pixels after resizing', (tester) async {
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      for (final width in [100, 200]) {
        await tester.pumpWidget(
          Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 5, top: 10),
              child: SizedBox(width: width.toDouble(), height: 50, child: surface),
            ),
          ),
        );
        expect(calls.last.method, 'setNativeHevcViewport');
        expect(calls.last.arguments, {'textureId': 7, 'x': 10, 'y': 20, 'width': width * 2, 'height': 100});
        expect(find.byType(Texture), findsNothing);
      }
    });

    testWidgets('Keeps the decoder texture on displays without a native surface', (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) async => false);
      await tester.pumpWidget(surface);
      await tester.pumpAndSettle();
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 7);
    });
  });
}
