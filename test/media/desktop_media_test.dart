import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/media/desktop_media.dart';

final class _WebRTCPlatform {
  _WebRTCPlatform(this.messenger);

  static const _methods = MethodChannel('FlutterWebRTC.Method');
  static const _codec = StandardMethodCodec();
  static const _peerEvents = 'FlutterWebRTC/peerConnectionEventtestPeer';
  static const _inputEvents = 'FlutterWebRTC/dataChannelEventtestPeertestInput';
  static const _track = <String, Object>{
    'id': 'testTrack',
    'label': 'testTrack',
    'kind': 'video',
    'enabled': true,
  };
  static const _rtpParameters = <String, Object>{
    'codecs': <Object>[],
    'headerExtensions': <Object>[],
    'rtcp': {'reducedSize': true},
    'encodings': [
      {'active': true},
    ],
  };
  static const _sender = <String, Object>{
    'senderId': 'testSender',
    'track': _track,
    'ownsTrack': false,
    'rtpParameters': _rtpParameters,
  };

  final TestDefaultBinaryMessenger messenger;
  final calls = <MethodCall>[];
  final gatheringRequested = Completer<void>();
  final disposalStarted = Completer<void>();
  Completer<void>? releaseDisposal;
  bool gathersImmediately = false;
  bool failsToAnswer = false;
  String localType = 'offer';
  String localSdp = 'v=0\r\na=candidate:test\r\n';

  void install() {
    messenger.setMockMethodCallHandler(_methods, _handle);
    for (final name in [
      _peerEvents,
      _inputEvents,
      'FlutterWebRTC.Event',
      'FlutterWebRTC/Texture1',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (_) async => null,
      );
    }
  }

  Future<Object?> _handle(MethodCall call) async {
    calls.add(call);
    return switch (call.method) {
      'createPeerConnection' => {'peerConnectionId': 'testPeer'},
      'createVideoRenderer' => {'textureId': 1},
      'createDataChannel' => {'id': 0, 'flutterId': 'testInput'},
      'addTransceiver' => {
        'direction': 'recvonly',
        'sender': _sender,
        'receiver': {
          'receiverId': 'testReceiver',
          'track': _track,
          'rtpParameters': _rtpParameters,
        },
      },
      'getDesktopSources' => {
        'sources': [
          for (final index in [0, 2])
            {
              'id': '$index',
              'name': 'Screen ${index + 1}',
              'type': 'screen',
              'thumbnailSize': {'width': 0, 'height': 0},
            },
        ],
      },
      'getDisplayMedia' => {
        'streamId': 'testScreen',
        'audioTracks': <Object>[],
        'videoTracks': [_track],
      },
      'addTrack' => _sender,
      'rtpSenderSetParameters' => {'result': true},
      'createOffer' => {'type': 'offer', 'sdp': 'v=0\r\n'},
      'createAnswer' when failsToAnswer => throw PlatformException(
        code: 'test',
      ),
      'createAnswer' => {'type': 'answer', 'sdp': 'v=0\r\n'},
      'getIceGatheringState' => _gatheringState(),
      'getLocalDescription' => {'type': localType, 'sdp': localSdp},
      'peerConnectionDispose' => _disposePeer(),
      _ => null,
    };
  }

  Map<String, String> _gatheringState() {
    gatheringRequested.complete();
    return {'state': gathersImmediately ? 'complete' : 'gathering'};
  }

  Future<void> _disposePeer() async {
    disposalStarted.complete();
    await releaseDisposal?.future;
  }

  Future<void> peerEvent(Map<String, Object> event) =>
      _event(_peerEvents, event);

  Future<void> inputEvent(Map<String, Object> event) =>
      _event(_inputEvents, event);

  Future<void> videoStreamAdded() => peerEvent({
    'event': 'onAddStream',
    'streamId': 'testRemote',
    'audioTracks': <Object>[],
    'videoTracks': [_track],
  });

  Future<void> videoSizeChanged(int width, int height) => _event(
    'FlutterWebRTC/Texture1',
    {'event': 'didTextureChangeVideoSize', 'width': width, 'height': height},
  );

  Future<void> _event(String channel, Map<String, Object> event) {
    return messenger.handlePlatformMessage(
      channel,
      _codec.encodeSuccessEnvelope(event),
      (_) {},
    );
  }

  List<dynamic> argumentsFor(String name) => [
    for (final call in calls)
      if (call.method == name) call.arguments,
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('$DesktopMedia', () {
    late _WebRTCPlatform platform;
    late DesktopMedia media;

    setUp(() {
      platform = _WebRTCPlatform(
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger,
      );
      platform.install();
      media = DesktopMedia(
        primaryDisplay: () async => (
          deviceName: 'testPrimary',
          sourceIndex: 2,
          width: 2560,
          height: 1440,
        ),
      );
    });

    test('Возвращает предложение после сбора локального кандидата', () async {
      final opening = media.openClient(onClosed: () {});
      await platform.gatheringRequested.future;

      expect(platform.argumentsFor('getLocalDescription'), isEmpty);

      await platform.peerEvent({
        'event': 'iceGatheringState',
        'state': 'complete',
      });
      final session = await opening;

      expect(session.offer, contains('a=candidate:'));
      await session.close();
    });

    test('Освобождает ресурсы без локальных кандидатов', () async {
      platform.gathersImmediately = true;
      platform.localSdp = 'v=0\r\n';

      await expectLater(
        media.openClient(onClosed: () {}),
        throwsA(isA<StateError>()),
      );

      expect(platform.argumentsFor('videoRendererDispose'), hasLength(1));
      expect(platform.argumentsFor('peerConnectionClose'), hasLength(1));
    });

    test('Отправляет ввод после открытия надёжного канала', () async {
      platform.gathersImmediately = true;
      final session = await media.openClient(onClosed: () {});
      await session.complete('answer');

      session.sendInput('too early');
      await platform.inputEvent({
        'event': 'dataChannelStateChanged',
        'id': 0,
        'state': 'open',
      });
      session.sendInput('key down');
      session.sendInput('key up');
      await session.close();

      final channel = platform.argumentsFor('createDataChannel').single as Map;
      expect(channel['dataChannelDict'], containsPair('ordered', true));
      expect(channel['dataChannelDict'], isNot(contains('maxRetransmits')));
      expect(platform.argumentsFor('dataChannelSend'), [
        containsPair('data', 'key down'),
        containsPair('data', 'key up'),
      ]);
    });

    test(
      'Ожидает готовность канала ввода после получения первого кадра',
      () async {
        platform.gathersImmediately = true;
        final session = await media.openClient(onClosed: () {});
        var returned = false;
        final waiting = session.waitUntilReady().then((_) => returned = true);

        await platform.videoStreamAdded();
        await platform.videoSizeChanged(1920, 1080);
        final returnedBeforeInput = returned;
        await platform.inputEvent({
          'event': 'dataChannelStateChanged',
          'id': 0,
          'state': 'open',
        });
        await waiting;
        await session.close();

        expect(returnedBeforeInput, isFalse);
        expect(returned, isTrue);
      },
    );

    test('Ограничивает ожидание первого изображения', () async {
      platform.gathersImmediately = true;
      final session = await media.openClient(onClosed: () {});

      await expectLater(
        session.waitUntilReady(timeout: Duration.zero),
        throwsA(isA<TimeoutException>()),
      );
      await session.close();
    });

    testWidgets('Показывает текстуру при появлении первого кадра', (
      tester,
    ) async {
      platform.gathersImmediately = true;
      final session = (await tester.runAsync(
        () => media.openClient(onClosed: () {}),
      ))!;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: session.buildSurface(),
        ),
      );
      expect(find.byType(Texture), findsNothing);
      expect(session.aspectRatio, isNull);

      await platform.videoStreamAdded();
      await platform.videoSizeChanged(1920, 1080);
      await tester.pump();

      expect(find.byType(Texture), findsOneWidget);
      expect(session.aspectRatio, closeTo(16 / 9, 0.0001));
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(session.close);
    });

    test(
      'Захватывает выбранный основной экран с заданным пределом FPS',
      () async {
        platform.gathersImmediately = true;
        platform.localType = 'answer';

        final session = await media.accept(
          'offer',
          width: 1920,
          height: 1080,
          fps: 60,
          onInput: (_) {},
          onClosed: () {},
        );

        final arguments =
            platform.argumentsFor('getDisplayMedia').single as Map;
        final video = arguments['constraints']['video'] as Map;
        expect(video['deviceId'], {'exact': '2'});
        expect(video['mandatory'], containsPair('frameRate', 60.0));
        final sender =
            platform.argumentsFor('rtpSenderSetParameters').single as Map;
        final encodings = sender['parameters']['encodings'] as List;
        expect(
          encodings.single,
          containsPair('scaleResolutionDownBy', closeTo(4 / 3, 0.0001)),
        );
        await session.close();
      },
    );

    test(
      'Освобождает захват и соединение при ошибке создания ответа',
      () async {
        platform.failsToAnswer = true;

        await expectLater(
          media.accept(
            'offer',
            width: 1280,
            height: 720,
            fps: 30,
            onInput: (_) {},
            onClosed: () {},
          ),
          throwsA(anything),
        );

        expect(platform.argumentsFor('streamDispose'), hasLength(1));
        expect(platform.argumentsFor('peerConnectionDispose'), hasLength(1));
        expect(platform.argumentsFor('peerConnectionClose'), hasLength(1));
      },
    );

    test(
      'Закрывает соединение один раз и уведомляет при обрыве связи',
      () async {
        platform.gathersImmediately = true;
        platform.releaseDisposal = Completer<void>();
        var notifications = 0;
        final session = await media.openClient(onClosed: () => notifications++);

        await platform.peerEvent({
          'event': 'peerConnectionState',
          'state': 'disconnected',
        });
        final closing = session.close();
        await platform.disposalStarted.future;
        final secondClose = session.close();
        platform.releaseDisposal!.complete();
        await Future.wait([closing, secondClose]);

        expect(notifications, 1);
        expect(platform.argumentsFor('dataChannelClose'), hasLength(1));
        expect(platform.argumentsFor('peerConnectionDispose'), hasLength(1));
        expect(platform.argumentsFor('peerConnectionClose'), hasLength(1));
        expect(platform.argumentsFor('videoRendererDispose'), hasLength(1));
      },
    );

    test('Принимает только текст из канала активного сеанса', () async {
      platform.gathersImmediately = true;
      platform.localType = 'answer';
      final messages = <String>[];
      final session = await media.accept(
        'offer',
        width: 1920,
        height: 1080,
        fps: 60,
        onInput: messages.add,
        onClosed: () {},
      );

      await platform.peerEvent({
        'event': 'didOpenDataChannel',
        'id': 0,
        'label': 'input',
        'flutterId': 'testInput',
      });
      await platform.inputEvent({
        'event': 'dataChannelReceiveMessage',
        'id': 0,
        'type': 'text',
        'data': 'input',
      });
      await platform.inputEvent({
        'event': 'dataChannelReceiveMessage',
        'id': 0,
        'type': 'binary',
        'data': Uint8List(0),
      });
      await session.close();
      await platform.inputEvent({
        'event': 'dataChannelReceiveMessage',
        'id': 0,
        'type': 'text',
        'data': 'late',
      });

      expect(messages, ['input']);
    });
  });
}
