import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:punk_stream_hopper/media/desktop_media.dart';
import 'package:punk_stream_hopper/platform/linux_hevc_surface.dart';
import 'package:punk_stream_hopper/platform/native_hevc_controls.dart';

const _fixture = String.fromEnvironment('PUNK_HEVC_TEST_FIXTURE');
const _width = int.fromEnvironment('PUNK_HEVC_TEST_WIDTH', defaultValue: 5120);
const _height = int.fromEnvironment('PUNK_HEVC_TEST_HEIGHT', defaultValue: 1440);
const _fps = int.fromEnvironment('PUNK_HEVC_TEST_FPS', defaultValue: 60);
const _directTcp = bool.fromEnvironment('PUNK_HEVC_TEST_DIRECT_TCP');
const _appTcp = bool.fromEnvironment('PUNK_HEVC_TEST_APP_TCP');
const _dropTcpSetup = bool.fromEnvironment('PUNK_HEVC_TEST_DROP_TCP_SETUP');
const _blockTcpSetup = bool.fromEnvironment('PUNK_HEVC_TEST_BLOCK_TCP_SETUP');
const _sctpTcp = bool.fromEnvironment('PUNK_HEVC_TEST_SCTP_TCP');
const _interval = Duration.microsecondsPerSecond;
const _headerBytes = 20;
const _capture = MethodChannel('punk_stream_hopper/macos');
const _events = MethodChannel('punk_macos/native_hevc_frames');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  group('$NativeHevcDecoder', () {
    testWidgets('Linux accepts two consecutive frames while the viewport changes', (tester) async {
      await tester.runAsync(() async {
        final frames = _Hevc.readAccessUnits(File(_fixture).readAsBytesSync());
        final decoder = NativeHevcDecoder.current!;
        final id = await decoder.createNativeHevcDecoder(width: _width, height: _height, fps: _fps, nativeSurface: true);
        const channel = MethodChannel('punk_stream_hopper/linux/hevc_decoder');
        Future<bool> push(int index) => decoder.pushNativeHevcFrame(
          textureId: id,
          data: frames[index % frames.length].data,
          timestampUs: index * _interval ~/ _fps,
          keyFrame: frames[index % frames.length].keyFrame,
        );
        try {
          var index = 0;
          for (final (width, height) in [(_width, _height), (_width * 3 ~/ 4, _height * 3 ~/ 4), (853, 241), (_width, _height)]) {
            await channel.invokeMethod<bool>('setNativeHevcViewport', {'textureId': id, 'x': 0, 'y': 0, 'width': width, 'height': height});
            final results = await Future.wait([push(index++), push(index++)]);
            expect(results, everyElement(isTrue));
          }
        } finally {
          await decoder.closeNativeHevcDecoder(id);
        }
      });
    }, skip: !Platform.isLinux || _fps <= 60 || _fixture.isEmpty || _directTcp || _appTcp);

    final transport = _directTcp || _appTcp ? 'Direct TCP' : 'SCTP';
    testWidgets(
      '$transport sends $_width × $_height HEVC '
      'at a target of $_fps FPS to a native texture',
      (tester) async {
        final frames = _Hevc.readAccessUnits(File(_fixture).readAsBytesSync());
        if (_directTcp) {
          await _Hevc.testDirectTcp(tester, frames);
          return;
        }
        final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const webRtc = 'FlutterWebRTC.Method';
        var droppedOpen = false;
        var droppedTicket = false;
        if (_appTcp && (_dropTcpSetup || _blockTcpSetup)) {
          messenger.setMockMessageHandler(webRtc, (bytes) async {
            const codec = StandardMethodCodec();
            final call = codec.decodeMethodCall(bytes!);
            if (call case MethodCall(method: 'dataChannelSend', arguments: {'data': final String message})) {
              if (!droppedOpen && message == '["native-hevc-tcp-open"]') {
                droppedOpen = true;
                return codec.encodeSuccessEnvelope(null);
              }
              if ((_blockTcpSetup || !droppedTicket) && message.startsWith('["native-hevc-tcp-ticket",')) {
                droppedTicket = true;
                return codec.encodeSuccessEnvelope(null);
              }
            }
            return messenger.delegate.send(webRtc, bytes);
          });
        }
        Timer? playback;
        var index = 0;
        var nextUnit = 0;
        var keyFrameRequests = 0;
        var producedBytes = 0;
        final cadence = Stopwatch();
        void emitFrame(_AccessUnit unit, int timestampUs) {
          const codec = StandardMethodCodec();
          producedBytes += unit.data.length;
          unawaited(
            messenger.handlePlatformMessage(
              _events.name,
              codec.encodeSuccessEnvelope({'data': unit.data, 'keyFrame': unit.keyFrame, 'timestampUs': timestampUs}),
              null,
            ),
          );
        }

        void scheduleFrame() {
          final deadlineUs = (index + 1) * Duration.microsecondsPerSecond ~/ _fps;
          final remainingUs = deadlineUs - cadence.elapsedMicroseconds;
          final delayMs = remainingUs <= 0 ? 0 : (remainingUs + 999) ~/ 1000;
          playback = Timer(Duration(milliseconds: delayMs), () {
            final unit = frames[nextUnit];
            nextUnit = (nextUnit + 1) % frames.length;
            emitFrame(unit, index++ * _interval ~/ _fps);
            scheduleFrame();
          });
        }

        messenger.setMockMethodCallHandler(_events, (_) async => null);
        messenger.setMockMethodCallHandler(_capture, (message) async {
          switch (message.method) {
            case 'startNativeHevcCapture':
              cadence.start();
              scheduleFrame();
            case 'requestNativeHevcKeyframe':
              keyFrameRequests++;
              final nextKeyFrame = frames.indexWhere((frame) => frame.keyFrame, nextUnit);
              nextUnit = nextKeyFrame < 0 ? 0 : nextKeyFrame;
              return null;
            case 'stopNativeHevcCapture':
              playback?.cancel();
            default:
              throw MissingPluginException(message.method);
          }
          return null;
        });

        MediaClientSession? client;
        MediaHostSession? host;
        try {
          final ready = await tester.runAsync(() async {
            final viewer = await const DesktopMedia().openClient(
              nativeHevc: true,
              tcpOnly: _sctpTcp,
              directTcpAddress: _appTcp ? InternetAddress.loopbackIPv4 : null,
              onClosed: () {},
            );
            client = viewer;
            debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
            try {
              host = await const DesktopMedia(screen: (sourceId: '1', width: _width, height: _height)).accept(
                viewer.offer,
                width: _width,
                height: _height,
                fps: _fps,
                directTcpAddress: _appTcp ? InternetAddress.loopbackIPv4 : null,
                onInput: (_) {},
                onClosed: () {},
              );
            } finally {
              debugDefaultTargetPlatformOverride = null;
            }
            await viewer.complete(host!.answer);
            await viewer.waitUntilReady();
            expect(viewer.aspectRatio, closeTo(_width / _height, 0.0001));
            if (_appTcp && (_dropTcpSetup || _blockTcpSetup)) {
              expect(droppedOpen, isTrue);
              expect(droppedTicket, isTrue);
            }
            return true;
          });
          if (ready != true) return;

          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: Center(child: client!.buildSurface()),
            ),
          );
          await tester.pump();
          expect(find.byType(Platform.isLinux && _fps > 60 ? LinuxHevcSurface : Texture), findsOneWidget);

          await tester.runAsync(() async {
            final firstFrame = index;
            final initialBytes = producedBytes;
            final initialRequests = keyFrameRequests;
            final elapsed = Stopwatch()..start();
            await Future<void>.delayed(const Duration(seconds: 3));
            final sourceFps = (index - firstFrame) * Duration.microsecondsPerSecond / elapsed.elapsedMicroseconds;
            final sourceMbps = (producedBytes - initialBytes) * 8 / elapsed.elapsedMicroseconds;
            final stats = client!.streamDiagnostics.value!;
            debugPrint(
              'Native HEVC loopback: ${stats.width}x${stats.height}, '
              'target $_fps, source ${sourceFps.toStringAsFixed(1)} FPS '
              'at ${sourceMbps.toStringAsFixed(1)} Mbps, '
              'decoded ${stats.fps?.toStringAsFixed(1)} FPS, '
              'route ${stats.candidateProtocol ?? 'unknown'}, '
              'received ${stats.bitrateMbps?.toStringAsFixed(1)} Mbps, '
              '${stats.averageDecodeMs?.toStringAsFixed(2)} ms, '
              '${keyFrameRequests - initialRequests} keyframe requests',
            );
            expect(stats.decoderImplementation, Platform.isLinux ? 'FFmpeg HEVC' : 'D3D11VA');
            expect((stats.width, stats.height), (_width, _height));
            expect(stats.fps, greaterThan(0));
            if (_appTcp && _blockTcpSetup) {
              expect(stats.candidateProtocol, isNot('tcp-direct'));
            }
            if (_appTcp && !_blockTcpSetup) {
              expect(stats.candidateProtocol, 'tcp-direct');

              playback?.cancel();
              await Future<void>.delayed(const Duration(seconds: 6));
              final diagnostics = client!.streamDiagnostics;
              expect(diagnostics.value?.fps, 0);
              final requestsBeforeResume = keyFrameRequests;
              final resumed = Completer<void>();
              void onFrameSample() {
                if (!resumed.isCompleted && (diagnostics.value?.fps ?? 0) > 0) {
                  resumed.complete();
                }
              }

              diagnostics.addListener(onFrameSample);
              try {
                emitFrame(frames[nextUnit], cadence.elapsedMicroseconds);
                await resumed.future.timeout(const Duration(seconds: 4));
                expect(diagnostics.value?.candidateProtocol, 'tcp-direct');
                expect(keyFrameRequests, requestsBeforeResume);
                debugPrint('Native HEVC loopback: resumed after six idle seconds');
              } finally {
                diagnostics.removeListener(onFrameSample);
              }
            }
          });
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.runAsync(() async {
            await client?.close();
            await host?.close();
          });
          playback?.cancel();
          messenger.setMockMethodCallHandler(_events, null);
          messenger.setMockMethodCallHandler(_capture, null);
          if (_appTcp && (_dropTcpSetup || _blockTcpSetup)) {
            messenger.setMockMessageHandler(webRtc, null);
          }
        }
      },
      skip: !(Platform.isWindows || Platform.isLinux) || _fixture.isEmpty,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}

typedef _AccessUnit = ({Uint8List data, bool keyFrame});

class _TcpFrameReader {
  _TcpFrameReader(Socket socket) : _chunks = StreamIterator(socket);

  final StreamIterator<Uint8List> _chunks;
  Uint8List _chunk = Uint8List(0);
  int _chunkOffset = 0;

  Future<Uint8List> read(int length) async {
    final result = Uint8List(length);
    var offset = 0;
    while (offset < length) {
      if (_chunkOffset == _chunk.length) {
        if (!await _chunks.moveNext()) {
          throw StateError('TCP benchmark ended mid-frame');
        }
        _chunk = _chunks.current;
        _chunkOffset = 0;
      }
      final remaining = _chunk.length - _chunkOffset;
      final size = remaining < length - offset ? remaining : length - offset;
      result.setRange(offset, offset + size, _chunk, _chunkOffset);
      _chunkOffset += size;
      offset += size;
    }
    return result;
  }

  Future<void> cancel() => _chunks.cancel();
}

abstract final class _Hevc {
  static Future<void> testDirectTcp(WidgetTester tester, List<_AccessUnit> frames) async {
    final controls = NativeHevcDecoder.current!;
    final connection = (await tester.runAsync(() async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      try {
        final accept = server.first;
        final source = await Socket.connect(server.address, server.port);
        source.setOption(SocketOption.tcpNoDelay, true);
        final target = await accept;
        try {
          final texture = await controls.createNativeHevcDecoder(width: _width, height: _height, fps: _fps);
          return (source: source, target: target, texture: texture);
        } catch (_) {
          source.destroy();
          target.destroy();
          rethrow;
        }
      } finally {
        await server.close();
      }
    }))!;

    try {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: Texture(textureId: connection.texture)),
        ),
      );
      expect(find.byType(Texture), findsOneWidget);

      await tester.runAsync(() async {
        final cadence = Stopwatch()..start();
        const count = _fps * 3;
        final delays = <int>[];
        final decodeTimes = <int>[];
        final receiver = _TcpFrameReader(connection.target);
        var firstFrameAfterIdle = 0;
        var activeUs = 0;
        var sourceBytes = 0;
        final read = () async {
          try {
            for (var index = 0; index <= count; index++) {
              final bytes = await receiver.read(_headerBytes);
              final header = ByteData.sublistView(bytes);
              final length = header.getUint32(0);
              expect(length, inInclusiveRange(1, 2 * 1024 * 1024));
              expect(header.getUint32(4), index);
              final frame = await receiver.read(length);
              final now = cadence.elapsedMicroseconds;
              final sentAt = header.getUint64(12);
              final keyFrame = header.getUint32(8) != 0;
              final displayed = await controls.pushNativeHevcFrame(
                textureId: connection.texture,
                data: frame,
                timestampUs: index * _interval ~/ _fps,
                keyFrame: keyFrame,
              );
              if (index == count) {
                expect(displayed, isTrue);
                firstFrameAfterIdle = cadence.elapsedMicroseconds - sentAt;
              } else if (displayed) {
                delays.add(now - sentAt);
                decodeTimes.add(cadence.elapsedMicroseconds - now);
              }
            }
          } finally {
            await receiver.cancel();
          }
        }();
        for (var index = 0; index <= count; index++) {
          final deadlineUs = index * _interval ~/ _fps;
          final waitUs = deadlineUs - cadence.elapsedMicroseconds;
          if (waitUs > 0) {
            await Future<void>.delayed(Duration(milliseconds: (waitUs + 999) ~/ 1000));
          }
          if (index == count) {
            activeUs = cadence.elapsedMicroseconds;
            await Future<void>.delayed(const Duration(seconds: 1));
          }
          final unit = index == count ? frames.firstWhere((frame) => frame.keyFrame) : frames[index % frames.length];
          if (index < count) sourceBytes += unit.data.length;
          final header = ByteData(_headerBytes)
            ..setUint32(0, unit.data.length)
            ..setUint32(4, index)
            ..setUint32(8, unit.keyFrame ? 1 : 0)
            ..setUint64(12, cadence.elapsedMicroseconds);
          connection.source.add(header.buffer.asUint8List());
          connection.source.add(unit.data);
          await connection.source.flush();
        }
        await read;
        expect(delays, isNotEmpty);
        delays.sort();
        decodeTimes.sort();
        debugPrint(
          'Direct TCP loopback: ${delays.length}/$count decoded at target $_fps, '
          'source ${(count * _interval / activeUs).toStringAsFixed(1)} FPS '
          'at ${(sourceBytes * 8 / activeUs).toStringAsFixed(1)} Mbps, '
          'receive p50 ${(delays[delays.length ~/ 2] / 1000).toStringAsFixed(2)} ms, '
          'p95 ${(delays[(delays.length - 1) * 95 ~/ 100] / 1000).toStringAsFixed(2)} ms, '
          'decode p50 ${(decodeTimes[decodeTimes.length ~/ 2] / 1000).toStringAsFixed(2)} ms, '
          'first frame after idle ${(firstFrameAfterIdle / 1000).toStringAsFixed(2)} ms',
        );
      });
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        connection.source.destroy();
        connection.target.destroy();
        await controls.closeNativeHevcDecoder(connection.texture);
      });
    }
  }

  static List<_AccessUnit> readAccessUnits(Uint8List data) {
    final boundaries = <int>[];
    final keyframes = <int>{};
    var currentFrame = -1;
    for (var index = 0; index + 5 < data.length; index++) {
      if (data[index] != 0 || data[index + 1] != 0) continue;
      final prefix = data[index + 2] == 1 ? 3 : (data[index + 2] == 0 && data[index + 3] == 1 ? 4 : 0);
      if (prefix == 0) continue;
      final type = (data[index + prefix] >> 1) & 0x3f;
      if (type == 35) {
        currentFrame = index;
        boundaries.add(currentFrame);
      } else if (type >= 16 && type <= 23) {
        keyframes.add(currentFrame);
      }
      index += prefix - 1;
    }
    if (boundaries.isEmpty || boundaries.first != 0) {
      throw const FormatException('The HEVC test stream must contain AUDs');
    }
    boundaries.add(data.length);
    return [
      for (var index = 0; index + 1 < boundaries.length; index++)
        (data: Uint8List.sublistView(data, boundaries[index], boundaries[index + 1]), keyFrame: keyframes.contains(boundaries[index])),
    ];
  }
}
