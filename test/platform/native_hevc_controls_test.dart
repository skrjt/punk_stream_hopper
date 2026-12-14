import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/platform/native_hevc_controls.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  for (final platform in [TargetPlatform.linux, TargetPlatform.windows, TargetPlatform.macOS]) {
    group('Native HEVC on ${platform.name}', () {
      final system = platform.name.toLowerCase();
      final channel = MethodChannel('punk_stream_hopper/$system');
      final decoder = platform == TargetPlatform.windows ? channel : MethodChannel('punk_stream_hopper/$system/hevc_decoder');
      final encoder = platform == TargetPlatform.macOS ? channel : MethodChannel('punk_stream_hopper/$system/hevc_capture');

      setUp(() => debugDefaultTargetPlatformOverride = platform);
      tearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(decoder, null);
        messenger.setMockMethodCallHandler(encoder, null);
      });

      test('Probes the selected profile and releases the temporary viewer texture', () async {
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(decoder, (call) async {
          calls.add(call);
          return call.method == 'createNativeHevcDecoder' ? 45 : null;
        });
        expect(await NativeHevcDecoder.current!.supports(width: 2560, height: 1440, fps: 120), isTrue);
        expect(calls.map((call) => call.method), ['createNativeHevcDecoder', 'closeNativeHevcDecoder']);
        expect(calls.first.arguments, {'width': 2560, 'height': 1440, 'fps': 120});
        expect(calls.last.arguments, {'textureId': 45});
      });

      test('Keeps standard WebRTC available if decoder setup fails', () async {
        messenger.setMockMethodCallHandler(decoder, (call) async => throw PlatformException(code: 'unsupported'));
        expect(await NativeHevcDecoder.current!.supports(width: 1920, height: 1080, fps: 120), isFalse);
        expect(NativeHevcDecoder.canRecover('${system}_native_hevc_keyframe'), isTrue);
        expect(NativeHevcDecoder.canRecover('${system}_native_hevc'), isFalse);
      });

      test('Starts the selected display with high frame rate settings', () async {
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(encoder, (call) async {
          calls.add(call);
          return call.method == 'supportsNativeHevcCapture' ? true : null;
        });
        final capture = NativeHevcCapture.current!;
        if (platform != TargetPlatform.macOS) expect(await capture.isAvailable(), isTrue);
        await capture.startNativeHevcCapture(sourceId: '4', width: 1920, height: 1080, fps: 120, bitrate: 40000000);
        expect(calls.last.method, 'startNativeHevcCapture');
        expect(calls.last.arguments, {'sourceId': '4', 'width': 1920, 'height': 1080, 'fps': 120, 'bitrate': 40000000});
        await capture.stopNativeHevcCapture();
        expect(calls.last.method, 'stopNativeHevcCapture');
      });
    });
  }
}
