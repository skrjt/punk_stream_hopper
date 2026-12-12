import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:punk_macos/punk_macos.dart';
import 'package:punk_stream_hopper/desktop/desktop_session_controller.dart';
import 'package:punk_stream_hopper/desktop/lan_desktop_platform.dart';
import 'package:punk_stream_hopper/desktop/macos_remote_desktop_platform.dart';
import 'package:punk_stream_hopper/media/desktop_media.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';

final class _LoopbackHttpOverrides extends HttpOverrides {}

final class _PreparedViewer
    implements RemoteDesktopPlatform<MediaDesktopClientSession> {
  _PreparedViewer(this.client);

  final MediaDesktopClientSession client;

  @override
  String get localName => 'Зритель';

  @override
  Stream<List<DiscoveredPeer>> get devices => const Stream.empty();

  @override
  HostGateway? get host => null;

  @override
  Future<MediaDesktopClientSession> connect(
    PairingInvitation invitation, {
    required VoidCallback onClosed,
    StreamProfile? profile,
  }) async => client;

  @override
  Future<void> close() async {}
}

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
  bool failsToSetCodecs = false;
  List<Map<String, Object>> receiverCodecs = [];
  List<Map<String, Object>> stats = [];
  String localType = 'offer';
  String localSdp = 'v=0\r\na=candidate:test\r\n';
  void Function(String)? onDataSent;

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
    if (call.method == 'dataChannelSend') {
      onDataSent?.call((call.arguments as Map)['data'] as String);
    }
    return switch (call.method) {
      'createPeerConnection' => {'peerConnectionId': 'testPeer'},
      'createVideoRenderer' => {'textureId': 1},
      'createDataChannel'
          when (call.arguments as Map)['label'] == 'clipboard-text-v1' =>
        {'id': 1, 'flutterId': 'testClipboard'},
      'createDataChannel' => {'id': 0, 'flutterId': 'testInput'},
      'addTransceiver' => {
        'transceiverId': 'testReceiverTransceiver',
        'direction': 'recvonly',
        'sender': _sender,
        'receiver': {
          'receiverId': 'testReceiver',
          'track': _track,
          'rtpParameters': _rtpParameters,
        },
      },
      'getRtpReceiverCapabilities' => {
        'codecs': receiverCodecs,
        'headerExtensions': <Object>[],
        'fecMechanisms': <Object>[],
      },
      'setCodecPreferences' when failsToSetCodecs => throw PlatformException(
        code: 'unsupported',
      ),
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
      'getStats' => {'stats': stats},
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

  group('$MacOsRemoteDesktopPlatform', () {
    const channel = MethodChannel('punk_stream_hopper/macos');
    const targetEvents = MethodChannel('punk_stream_hopper/macos/target');
    const profile = (width: 1920, height: 1080, fps: 30);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late MacOsRemoteDesktopPlatform macos;

    setUp(() {
      macos = MacOsRemoteDesktopPlatform(
        controls: const MacOsDesktopControls(),
        discovery: null,
      );
    });
    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(targetEvents, null);
    });

    for (final permission in [
      'screen_permission',
      'accessibility_permission',
    ]) {
      test(
        'Отказ macOS ($permission) виден в хабе и блокирует приглашение',
        () async {
          final calls = <String>[];
          const message = 'Выдайте разрешение в настройках macOS.';
          var allowed = false;
          messenger.setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            if (!allowed) {
              throw PlatformException(
                code: 'macos_host_$permission',
                message: message,
              );
            }
            return null;
          });
          final controller = DesktopSessionController(
            platform: macos,
            fullscreen: (_) async {},
          );
          addTearDown(() async {
            await controller.shutdown();
            controller.dispose();
          });

          Future<void> start() => controller.startHosting();
          await start();
          expect(controller.statusMessage, message);
          expect(controller.hostInvitation, isNull);
          expect(calls, ['prepareHosting']);

          allowed = true;
          await start();
          expect(controller.statusMessage, isNull);
          expect(controller.hostInvitation, startsWith('punk://'));
          expect(calls, ['prepareHosting', 'prepareHosting']);
        },
      );
    }

    test('Остановка приёма освобождает дисплей после захвата', () async {
      final webRtc = _WebRTCPlatform(messenger)
        ..localType = 'answer'
        ..gathersImmediately = true
        ..install();
      final calls = <String>[];
      messenger.setMockMethodCallHandler(targetEvents, (_) async => null);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'prepareHosting':
            expect(call.arguments, isNull);
          case 'pinInputTarget':
            expect(call.arguments, {
              'width': 3440,
              'height': 1440,
              'primary': false,
            });
            return {'sourceId': '2', 'width': 3440, 'height': 1440};
          case 'releaseHostingDisplay':
            expect(webRtc.argumentsFor('streamDispose'), hasLength(1));
        }
        return null;
      });

      final host = await macos.startHosting(profile);
      addTearDown(() async {
        await host.close();
        await macos.close();
      });
      final invite = PairingInvitation.parse(
        host.invitation.code.replaceFirst(
          host.invitation.endpoint.host,
          '127.0.0.1',
        ),
      );
      await HttpOverrides.runWithHttpOverrides(
        () => signalOffer(
          invite,
          'offer',
          profile: (width: 2560, height: 1440, fps: 30),
          displayMode: StreamDisplayMode.extended,
          desktopSize: (width: 3440, height: 1440),
        ),
        _LoopbackHttpOverrides(),
      );

      await Future.wait([host.close(), host.close()]);

      expect(calls, [
        'prepareHosting',
        'pinInputTarget',
        'clearInputTarget',
        'releaseHostingDisplay',
      ]);
    });

    test(
      'Обрыв освобождает удерживаемый ввод и отменяет ожидающий ввод',
      () async {
        final webRtc = _WebRTCPlatform(messenger)
          ..localType = 'answer'
          ..gathersImmediately = true
          ..install();
        final calls = <String>[];
        final keyStarted = Completer<void>();
        final finishKey = Completer<void>();
        final cleared = Completer<void>();
        final held = <String>{};
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          switch (call.method) {
            case 'pinInputTarget':
              expect((call.arguments as Map)['primary'], isTrue);
              return {'sourceId': '2', 'width': 2560, 'height': 1440};
            case 'button':
              held.add('button');
            case 'key':
              held.add('key');
              keyStarted.complete();
              await finishKey.future;
            case 'clearInputTarget':
              held.clear();
              cleared.complete();
          }
          return null;
        });
        final host = await macos.startHosting(profile);
        addTearDown(() async {
          if (!finishKey.isCompleted) finishKey.complete();
          await host.close();
          await macos.close();
        });
        final invite = PairingInvitation.parse(
          host.invitation.code.replaceFirst(
            host.invitation.endpoint.host,
            '127.0.0.1',
          ),
        );
        await HttpOverrides.runWithHttpOverrides(
          () => signalOffer(invite, 'offer'),
          _LoopbackHttpOverrides(),
        );
        await webRtc.peerEvent({
          'event': 'didOpenDataChannel',
          'id': 0,
          'label': 'input',
          'flutterId': 'testInput',
        });

        Future<void> send(String data) => webRtc.inputEvent({
          'event': 'dataChannelReceiveMessage',
          'id': 0,
          'type': 'text',
          'data': data,
        });
        await send('[1,1,true,0.5,0.5]');
        await send('[3,458756,true]');
        await keyStarted.future;
        await send('[0,0.25,0.25]');
        expect(held, {'button', 'key'});

        await webRtc.peerEvent({
          'event': 'peerConnectionState',
          'state': 'disconnected',
        });
        expect(cleared.isCompleted, isFalse);
        finishKey.complete();
        await cleared.future;
        await host.close();
        expect(held, isEmpty);
        expect(calls, [
          'prepareHosting',
          'pinInputTarget',
          'button',
          'key',
          'clearInputTarget',
          'releaseHostingDisplay',
        ]);
        expect(webRtc.argumentsFor('peerConnectionClose'), hasLength(1));
        expect(webRtc.argumentsFor('streamDispose'), hasLength(1));
      },
    );
  });

  group('$DesktopMedia', () {
    late _WebRTCPlatform platform;
    late DesktopMedia media;

    setUp(() {
      platform = _WebRTCPlatform(
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger,
      );
      platform.install();
      media = const DesktopMedia(
        screen: (sourceId: '2', width: 2560, height: 1440),
      );
    });

    for (final (target, lowLatency) in [
      (TargetPlatform.macOS, false),
      (TargetPlatform.windows, true),
    ]) {
      test('Настраивает буфер воспроизведения для ${target.name}', () async {
        final wasInitialized = WebRTC.initialized;
        final previousTarget = debugDefaultTargetPlatformOverride;
        WebRTC.initialized = false;
        debugDefaultTargetPlatformOverride = target;
        addTearDown(() {
          WebRTC.initialized = wasInitialized;
          debugDefaultTargetPlatformOverride = previousTarget;
        });
        platform.gathersImmediately = true;
        final session = await media.openClient(onClosed: () {});
        addTearDown(session.close);

        expect(platform.calls.first.method, 'initialize');
        final options = platform.argumentsFor('initialize').single['options'];
        expect(options, lowLatency ? {'zeroPlayoutDelay': true} : isEmpty);
      });
    }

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

    group('ICE по TCP', () {
      const udp = 'a=candidate:tcp 1 UDP 2122260223 192.168.0.2 53729 typ host';
      const tcp =
          'a=candidate:2 1 TcP 1518280447 192.168.0.2 9 typ host tcptype active';
      const mediaLine = 'm=video 53729 UDP/TLS/RTP/SAVPF 96';
      const mixed = 'v=0\r\n$mediaLine\r\n$udp\r\n$tcp\r\na=end-of-candidates';
      const filtered = 'v=0\r\n$mediaLine\r\n$tcp\r\na=end-of-candidates';
      const onlyUdp = 'v=0\n$udp';
      const onlyTcp = 'v=0\n$tcp';

      setUp(() {
        platform.gathersImmediately = true;
        platform.localSdp = mixed;
      });

      test(
        'В эксперименте фильтрует оффер и входящий ответ по протоколу',
        () async {
          final session = await media.openClient(
            onClosed: () {},
            tcpOnly: true,
          );
          addTearDown(session.close);
          expect(session.offer, filtered);

          await session.complete('v=0\n$udp\n$tcp');
          expect(platform.argumentsFor('setRemoteDescription'), [
            containsPair('description', {'type': 'answer', 'sdp': onlyTcp}),
          ]);
        },
      );

      test('По умолчанию сохраняет UDP и TCP в исходном SDP', () async {
        final session = await media.openClient(onClosed: () {});
        addTearDown(session.close);
        expect(session.offer, mixed);

        await session.complete(mixed);
        expect(platform.argumentsFor('setRemoteDescription'), [
          containsPair('description', {'type': 'answer', 'sdp': mixed}),
        ]);
      });

      for (final (offer, answer) in [(onlyTcp, filtered), (mixed, mixed)]) {
        test(
          offer == onlyTcp ? 'Хост исключает UDP' : 'Хост сохраняет UDP',
          () async {
            platform.localType = 'answer';
            final session = await media.accept(
              offer,
              width: 1920,
              height: 1080,
              fps: 60,
              onInput: (_) {},
              onClosed: () {},
            );
            addTearDown(session.close);
            expect(session.answer, answer);
            expect(platform.argumentsFor('setRemoteDescription'), [
              containsPair('description', {'type': 'offer', 'sdp': offer}),
            ]);
          },
        );
      }

      test('Сообщает об отсутствии локальных кандидатов TCP', () async {
        platform.localSdp = onlyUdp;
        await expectLater(
          media.openClient(onClosed: () {}, tcpOnly: true),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('TCP'),
            ),
          ),
        );
        expect(platform.argumentsFor('peerConnectionClose'), hasLength(1));
        expect(platform.argumentsFor('videoRendererDispose'), hasLength(1));
      });

      test('Не передаёт ответ без TCP в нативный WebRTC', () async {
        final session = await media.openClient(onClosed: () {}, tcpOnly: true);
        addTearDown(session.close);
        await expectLater(
          session.complete(onlyUdp),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('TCP'),
            ),
          ),
        );
        expect(platform.argumentsFor('setRemoteDescription'), isEmpty);
      });
    });

    group('ICE с закреплёнными LAN-адресами', () {
      const local = '192.168.0.2';
      const remote = '192.168.0.3';
      const localUdp = 'a=candidate:1 1 UDP 2122260223 $local 53729 typ host';
      const localTcp =
          'a=candidate:2 1 TCP 1518280447 $local 9 typ host tcptype active';
      const remoteUdp = 'a=candidate:3 1 UDP 2122260223 $remote 53730 typ host';
      const remoteTcp =
          'a=candidate:4 1 TCP 1518280447 $remote 9 typ host tcptype active';
      const otherUdp =
          'a=candidate:5 1 UDP 2122260223 192.168.0.20 53731 typ host';
      const vpnTcp =
          'a=candidate:6 1 TCP 1518280447 10.0.0.8 9 typ host tcptype active';
      const relatedUdp =
          'a=candidate:7 1 UDP 2122260223 10.0.0.8 53731 typ srflx raddr $local rport 53729';

      setUp(() {
        platform.gathersImmediately = true;
        platform.localSdp =
            'v=0\r\n$otherUdp\r\n$localUdp\r\n$vpnTcp\r\n'
            '$relatedUdp\r\n$localTcp\r\na=end-of-candidates';
      });

      Future<MediaClientSession> open({
        bool tcpOnly = false,
        VoidCallback? onClosed,
      }) => media.openClient(
        onClosed: onClosed ?? () {},
        tcpOnly: tcpOnly,
        localLanAddress: local,
        remoteLanAddress: remote,
      );

      for (final tcpOnly in [false, true]) {
        test(
          tcpOnly
              ? 'LAN и TCP применяются одновременно'
              : 'LAN сохраняет UDP и TCP',
          () async {
            final session = await open(tcpOnly: tcpOnly);
            addTearDown(session.close);
            expect(
              session.offer,
              tcpOnly
                  ? 'v=0\r\n$localTcp\r\na=end-of-candidates'
                  : 'v=0\r\n$localUdp\r\n$localTcp\r\na=end-of-candidates',
            );

            await session.complete('v=0\n$vpnTcp\n$remoteTcp\n$remoteUdp');
            expect(platform.argumentsFor('setRemoteDescription'), [
              containsPair('description', {
                'type': 'answer',
                'sdp': tcpOnly
                    ? 'v=0\n$remoteTcp\n'
                    : 'v=0\n$remoteTcp\n$remoteUdp',
              }),
            ]);
          },
        );
      }

      test('Для закрепления нужны два адреса', () async {
        await expectLater(
          media.openClient(onClosed: () {}, localLanAddress: local),
          throwsArgumentError,
        );
        expect(platform.argumentsFor('createPeerConnection'), isEmpty);
      });

      test(
        'Не подставляет другие адреса при отсутствии точного кандидата',
        () async {
          final session = await open();
          addTearDown(session.close);
          await expectLater(
            session.complete('v=0\n$vpnTcp\n$otherUdp'),
            throwsA(
              isA<FormatException>().having(
                (error) => error.message,
                'message',
                contains(remote),
              ),
            ),
          );
          expect(platform.argumentsFor('setRemoteDescription'), isEmpty);
        },
      );

      test(
        'Не подставляет другой локальный адрес при создании оффера',
        () async {
          platform.localSdp = 'v=0\n$vpnTcp\n$otherUdp';
          await expectLater(
            open(),
            throwsA(
              isA<FormatException>().having(
                (error) => error.message,
                'message',
                contains(local),
              ),
            ),
          );
          expect(platform.argumentsFor('peerConnectionClose'), hasLength(1));
        },
      );

      Future<void> reportSelectedPair(
        String localCandidate,
        String remoteCandidate,
      ) => platform.peerEvent({
        'event': 'onSelectedCandidatePairChanged',
        'local': {'candidate': localCandidate.substring(2)},
        'remote': {'candidate': remoteCandidate.substring(2)},
      });

      Future<void> showFirstFrame() async {
        await platform.videoStreamAdded();
        await platform.videoSizeChanged(1920, 1080);
        await platform.inputEvent({
          'event': 'dataChannelStateChanged',
          'id': 0,
          'state': 'open',
        });
      }

      test(
        'Подтверждает точную пару и закрывает сеанс, если ICE сменит маршрут',
        () async {
          final closed = Completer<void>();
          final session = await open(onClosed: closed.complete);
          addTearDown(session.close);
          await session.complete('v=0\n$remoteUdp');
          await reportSelectedPair(localUdp, remoteUdp);
          await showFirstFrame();
          await session.waitUntilReady();

          await reportSelectedPair(localUdp, otherUdp);
          await closed.future.timeout(const Duration(seconds: 1));
          await session.close();
          expect(platform.argumentsFor('peerConnectionClose'), hasLength(1));
        },
      );

      test(
        'Проверяет адрес выбранной пары по статистике при отсутствии события',
        () async {
          platform.stats = [
            {
              'id': 'local',
              'type': 'local-candidate',
              'timestamp': 1000000,
              'values': {'address': local, 'protocol': 'udp'},
            },
            {
              'id': 'remote',
              'type': 'remote-candidate',
              'timestamp': 1000000,
              'values': {'address': '10.0.0.8', 'protocol': 'udp'},
            },
            {
              'id': 'route',
              'type': 'candidate-pair',
              'timestamp': 1000000,
              'values': {
                'state': 'succeeded',
                'nominated': true,
                'localCandidateId': 'local',
                'remoteCandidateId': 'remote',
              },
            },
          ];
          final session = await open();
          addTearDown(session.close);
          await session.complete('v=0\n$remoteUdp');
          await showFirstFrame();
          await expectLater(
            session.waitUntilReady(),
            throwsA(
              isA<FormatException>().having(
                (error) => error.message,
                'message',
                contains('LAN'),
              ),
            ),
          );
        },
      );
    });

    group('Предпочтение видеокодеков в Windows', () {
      const vp8 = {'mimeType': 'video/VP8', 'clockRate': 90000};
      const h264Baseline = {
        'mimeType': 'video/H264',
        'clockRate': 90000,
        'sdpFmtpLine': 'packetization-mode=1;profile-level-id=42e01f',
      };
      const h264High = {
        'mimeType': 'video/H264',
        'clockRate': 90000,
        'sdpFmtpLine': 'packetization-mode=1;profile-level-id=640c1f',
      };
      const rtx = {'mimeType': 'video/rtx', 'clockRate': 90000};
      const hevc = {'mimeType': 'video/H265', 'clockRate': 90000};
      const vp9 = {'mimeType': 'video/VP9', 'clockRate': 90000};

      setUp(() {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        platform.gathersImmediately = true;
      });
      tearDown(() => debugDefaultTargetPlatformOverride = null);

      test(
        'Предлагает H.264 первым и сохраняет остальные возможности',
        () async {
          platform.receiverCodecs = [vp8, h264Baseline, rtx, h264High];
          final session = await media.openClient(onClosed: () {});
          addTearDown(session.close);

          expect(platform.argumentsFor('getRtpReceiverCapabilities'), [
            {'kind': 'video'},
          ]);
          expect(platform.argumentsFor('setCodecPreferences'), [
            {
              'peerConnectionId': 'testPeer',
              'transceiverId': 'testReceiverTransceiver',
              'codecs': [h264Baseline, h264High, vp8, rtx],
            },
          ]);
          final methods = platform.calls.map((call) => call.method).toList();
          expect(
            methods.indexOf('setCodecPreferences'),
            lessThan(methods.indexOf('createOffer')),
          );
        },
      );

      test('При отсутствии H.264 использует штатный порядок', () async {
        platform.receiverCodecs = [vp8, rtx];
        final session = await media.openClient(onClosed: () {});
        addTearDown(session.close);

        expect(session.offer, contains('a=candidate:'));
        expect(platform.argumentsFor('setCodecPreferences'), isEmpty);
      });

      test('Предпочитает HEVC, сохраняя H.264 для совместимости', () async {
        platform.receiverCodecs = [vp8, h264Baseline, hevc, rtx];
        final session = await const DesktopMedia(preferHevc: true)
            .openClient(onClosed: () {});
        addTearDown(session.close);

        expect(platform.argumentsFor('setCodecPreferences'), [
          containsPair('codecs', [hevc, h264Baseline, vp8, rtx]),
        ]);
      });

      test('Использует H.264, если HEVC отсутствует', () async {
        platform.receiverCodecs = [vp8, h264Baseline, rtx];
        final session = await const DesktopMedia(preferHevc: true)
            .openClient(onClosed: () {});
        addTearDown(session.close);

        expect(platform.argumentsFor('setCodecPreferences'), [
          containsPair('codecs', [h264Baseline, vp8, rtx]),
        ]);
      });

      test(
        'Предпочитает запрошенный VP9 и оставляет H.264 в предложении',
        () async {
          platform.receiverCodecs = [vp8, h264Baseline, vp9, rtx];
          final session = await const DesktopMedia(preferredVideoCodec: 'VP9')
              .openClient(onClosed: () {});
          addTearDown(session.close);

          expect(platform.argumentsFor('setCodecPreferences'), [
            containsPair('codecs', [vp9, h264Baseline, vp8, rtx]),
          ]);
        },
      );

      test('Продолжает согласование при отказе нативного API', () async {
        platform
          ..receiverCodecs = [vp8, h264Baseline]
          ..failsToSetCodecs = true;
        final session = await media.openClient(onClosed: () {});
        addTearDown(session.close);

        expect(platform.argumentsFor('setCodecPreferences'), hasLength(1));
        expect(session.offer, contains('a=candidate:'));
      });

      test(
        'Предпочитает H.264 High с сохранением остальных профилей',
        () async {
          platform.receiverCodecs = [vp8, h264Baseline, h264High, rtx];
          final session = await const DesktopMedia(
            preferredVideoCodec: 'H264-High',
          ).openClient(onClosed: () {});
          addTearDown(session.close);

          expect(platform.argumentsFor('setCodecPreferences'), [
            containsPair('codecs', [h264High, h264Baseline, vp8, rtx]),
          ]);
        },
      );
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

      final channels = platform.argumentsFor('createDataChannel').cast<Map>();
      final channel = channels.singleWhere(
        (value) => value['label'] == 'input',
      );
      final clipboard = channels.singleWhere(
        (value) => value['label'] == 'clipboard-text-v1',
      );
      expect(channel['dataChannelDict'], containsPair('ordered', true));
      expect(channel['dataChannelDict'], isNot(contains('maxRetransmits')));
      expect(clipboard['dataChannelDict'], containsPair('ordered', true));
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

    test('Зритель восстанавливает качество при возврате фокуса', () async {
      platform.gathersImmediately = true;
      final session = await media.openClient(onClosed: () {});
      final client = MediaDesktopClientSession(session, (
        width: 3440,
        height: 1440,
      ));
      final controller = DesktopSessionController(
        platform: _PreparedViewer(client),
        fullscreen: (_) async {},
      );
      addTearDown(() async {
        await controller.shutdown();
        controller.dispose();
      });
      await platform.inputEvent({
        'event': 'dataChannelStateChanged',
        'id': 0,
        'state': 'open',
      });
      final invite = PairingInvitation.create(
        address: '127.0.0.1',
        port: 54321,
      );
      const selected = (width: 1920, height: 1080, fps: 30);
      await controller.connect(invite.code, profile: selected);
      expect(controller.reduceQualityWhenUnfocused, isFalse);
      controller.setReduceQualityWhenUnfocused(true);

      final messages = StreamController<List<dynamic>>();
      final iterator = StreamIterator(messages.stream);
      addTearDown(() async {
        platform.onDataSent = null;
        await iterator.cancel();
        await messages.close();
      });
      platform.onDataSent = (payload) {
        final frame = jsonDecode(payload) as List<dynamic>;
        if (frame.first == 'stream-profile') messages.add(frame);
      };
      Future<void> acknowledge(List<dynamic> request) => platform.inputEvent({
        'event': 'dataChannelReceiveMessage',
        'id': 0,
        'type': 'text',
        'data': jsonEncode(['stream-profile-ack', ...request.skip(1)]),
      });

      controller.setViewerActive(false);
      expect(
        await iterator.moveNext().timeout(const Duration(seconds: 2)),
        isTrue,
      );
      final background = iterator.current;
      expect(background.last, 15);
      expect(
        (background[2] as int) * (background[3] as int),
        lessThanOrEqualTo(1280 * 720),
      );

      controller.setViewerActive(true);
      await acknowledge(background);
      expect(
        await iterator.moveNext().timeout(const Duration(seconds: 2)),
        isTrue,
      );
      final restored = iterator.current;
      final expected = client.encodingProfile(selected);
      expect(restored.skip(2), [expected.width, expected.height, expected.fps]);
      expect(controller.requestedStreamProfile, selected);
      await acknowledge(restored);
    });

    test(
      'Показывает параметры декодированного потока и выбранного ICE-маршрута',
      () async {
        platform.gathersImmediately = true;
        platform.stats = [
          {
            'id': 'video',
            'type': 'inbound-rtp',
            'timestamp': 1000000,
            'values': {
              'kind': 'video',
              'framesPerSecond': 58,
              'jitter': 0.035,
              'codecId': 'video-codec',
              'framesDropped': 11,
              'framesDecoded': 100,
              'totalDecodeTime': 0.3,
              'keyFramesDecoded': 1,
              'freezeCount': 3,
              'decoderImplementation': 'D3D11',
              'jitterBufferDelay': 2.0,
              'jitterBufferEmittedCount': 100,
            },
          },
          {
            'id': 'video-codec',
            'type': 'codec',
            'timestamp': 1000000,
            'values': {'mimeType': 'video/H264'},
          },
          {
            'id': 'transport',
            'type': 'transport',
            'timestamp': 1000000,
            'values': {'selectedCandidatePairId': 'route'},
          },
          {
            'id': 'route',
            'type': 'candidate-pair',
            'timestamp': 1000000,
            'values': {
              'currentRoundTripTime': 0.04,
              'localCandidateId': 'local',
              'remoteCandidateId': 'remote',
            },
          },
          {
            'id': 'local',
            'type': 'local-candidate',
            'timestamp': 1000000,
            'values': {'protocol': 'udp'},
          },
          {
            'id': 'remote',
            'type': 'remote-candidate',
            'timestamp': 1000000,
            'values': {'protocol': 'UDP'},
          },
        ];
        final session = await media.openClient(onClosed: () {});
        addTearDown(session.close);
        await platform.videoStreamAdded();
        await platform.videoSizeChanged(2560, 1440);
        await platform.inputEvent({
          'event': 'dataChannelStateChanged',
          'id': 0,
          'state': 'open',
        });
        await session.waitUntilReady();
        await Future<void>.delayed(Duration.zero);

        final measured = session.streamDiagnostics.value!;
        expect(
          (measured.width, measured.height, measured.fps),
          (2560, 1440, 58.0),
        );
        expect(measured.jitterMs, 35);
        expect(measured.roundTripMs, 40);
        expect(measured.candidateProtocol, 'UDP');
        expect(measured.codec, 'H.264');
        expect(measured.jitterBufferMs, isNull);
        expect(measured.averageDecodeMs, isNull);
        expect(measured.decoderImplementation, 'D3D11');
        expect(measured.host, isNull);

        final updated = Completer<void>();
        session.streamDiagnostics.addListener(() {
          if (session.streamDiagnostics.value?.droppedFrames != null &&
              !updated.isCompleted) {
            updated.complete();
          }
        });
        platform.stats[0] = {
          ...platform.stats[0],
          'timestamp': 2500000,
          'values': {
            ...platform.stats[0]['values'] as Map<String, Object>,
            'framesDropped': 14,
            'framesDecoded': 120,
            'totalDecodeTime': 0.38,
            'keyFramesDecoded': 2,
            'freezeCount': 4,
            'jitterBufferDelay': 2.6,
            'jitterBufferEmittedCount': 120,
          },
        };
        await updated.future.timeout(const Duration(seconds: 4));
        expect(
          session.streamDiagnostics.value!.jitterBufferMs,
          closeTo(30, 0.01),
        );
        expect(session.streamDiagnostics.value!.droppedFrames, 3);
        expect(
          session.streamDiagnostics.value!.averageDecodeMs,
          closeTo(4, 0.01),
        );
        expect(session.streamDiagnostics.value!.keyFramesDecoded, 1);
        expect(session.streamDiagnostics.value!.freezeCount, 1);
      },
    );

    test('Показывает TCP по кандидату выбранной ICE-пары', () async {
      platform.gathersImmediately = true;
      platform.stats = [
        {
          'id': 'unselected',
          'type': 'local-candidate',
          'timestamp': 1000000,
          'values': {'protocol': 'udp'},
        },
        {
          'id': 'selected',
          'type': 'remote-candidate',
          'timestamp': 1000000,
          'values': {'protocol': 'tcp'},
        },
        {
          'id': 'route',
          'type': 'candidate-pair',
          'timestamp': 1000000,
          'values': {
            'nominated': true,
            'state': 'succeeded',
            'remoteCandidateId': 'selected',
          },
        },
      ];
      final session = await media.openClient(onClosed: () {});
      addTearDown(session.close);
      await platform.videoStreamAdded();
      await platform.videoSizeChanged(1920, 1080);
      await platform.inputEvent({
        'event': 'dataChannelStateChanged',
        'id': 0,
        'state': 'open',
      });
      await session.waitUntilReady();
      await Future<void>.delayed(Duration.zero);

      expect(session.streamDiagnostics.value?.candidateProtocol, 'TCP');
    });

    test(
      'Зритель принимает статистику только в ответ на свой запрос',
      () async {
        platform.gathersImmediately = true;
        final requested = Completer<int>();
        platform.onDataSent = (payload) {
          if (jsonDecode(payload) case ['host-stats', final int id]
              when !requested.isCompleted) {
            requested.complete(id);
          }
        };
        final session = await media.openClient(onClosed: () {});
        addTearDown(session.close);
        await platform.videoStreamAdded();
        await platform.videoSizeChanged(2560, 1440);
        await platform.inputEvent({
          'event': 'dataChannelStateChanged',
          'id': 0,
          'state': 'open',
        });
        await session.waitUntilReady();
        final id = await requested.future;

        Future<void> reply(List<Object?> values) => platform.inputEvent({
          'event': 'dataChannelReceiveMessage',
          'id': 0,
          'type': 'text',
          'data': jsonEncode(values),
        });
        await reply([
          'host-stats-reply',
          id + 1,
          60,
          50,
          4.5,
          12.5,
          'cpu',
          'VideoToolbox',
          true,
        ]);
        await reply([
          'host-stats-reply',
          id,
          60,
          50,
          4.5,
          12.5,
          'cpu',
          'x' * 256,
          true,
        ]);
        expect(session.streamDiagnostics.value?.host, isNull);

        final updated = Completer<void>();
        session.streamDiagnostics.addListener(() {
          if (session.streamDiagnostics.value?.host != null &&
              !updated.isCompleted) {
            updated.complete();
          }
        });
        await reply([
          'host-stats-reply',
          id,
          60,
          50,
          4.5,
          12.5,
          'cpu',
          'VideoToolbox',
          true,
        ]);
        await updated.future.timeout(const Duration(seconds: 4));
        expect(session.streamDiagnostics.value!.host, (
          captureFps: 60.0,
          encodedFps: 50.0,
          averageEncodeMs: 4.5,
          availableOutgoingMbps: 12.5,
          qualityLimitationReason: 'cpu',
          encoderImplementation: 'VideoToolbox',
          powerEfficientEncoder: true,
        ));
      },
    );

    test(
      'Хост возвращает статистику видео и выбранного исходящего маршрута',
      () async {
        platform.gathersImmediately = true;
        platform.localType = 'answer';
        platform.stats = [
          {
            'id': 'video',
            'type': 'outbound-rtp',
            'timestamp': 1000000,
            'values': {
              'kind': 'video',
              'framesPerSecond': 54,
              'framesEncoded': 100,
              'totalEncodeTime': 0.4,
              'mediaSourceId': 'screen',
              'transportId': 'video-transport',
              'qualityLimitationReason': 'bandwidth',
              'encoderImplementation': 'VideoToolbox',
              'powerEfficientEncoder': true,
            },
          },
          {
            'id': 'screen',
            'type': 'media-source',
            'timestamp': 1000000,
            'values': {'kind': 'video', 'framesPerSecond': 60},
          },
          {
            'id': 'other-transport',
            'type': 'transport',
            'timestamp': 1000000,
            'values': {'selectedCandidatePairId': 'other-route'},
          },
          {
            'id': 'video-transport',
            'type': 'transport',
            'timestamp': 1000000,
            'values': {'selectedCandidatePairId': 'video-route'},
          },
          {
            'id': 'video-route',
            'type': 'candidate-pair',
            'timestamp': 1000000,
            'values': {'availableOutgoingBitrate': 12500000},
          },
        ];
        final session = await media.accept(
          'offer',
          width: 2560,
          height: 1440,
          fps: 60,
          onInput: (_) =>
              fail('Диагностика не должна попадать в управление ПК'),
          onClosed: () {},
        );
        addTearDown(session.close);
        await platform.peerEvent({
          'event': 'didOpenDataChannel',
          'id': 0,
          'label': 'input',
          'flutterId': 'testInput',
        });
        Future<void> request(int id) => platform.inputEvent({
          'event': 'dataChannelReceiveMessage',
          'id': 0,
          'type': 'text',
          'data': jsonEncode(['host-stats', id]),
        });
        List<Object?> lastReply() {
          final arguments =
              platform.argumentsFor('dataChannelSend').last as Map;
          return jsonDecode(arguments['data'] as String) as List<Object?>;
        }

        await request(1);
        await Future<void>.delayed(Duration.zero);
        expect(lastReply(), [
          'host-stats-reply',
          1,
          60,
          54,
          null,
          12.5,
          'bandwidth',
          'VideoToolbox',
          true,
        ]);

        await request(2);
        expect(platform.argumentsFor('getStats'), hasLength(1));
        platform.stats[0] = {
          ...platform.stats[0],
          'timestamp': 2000000,
          'values': {
            ...platform.stats[0]['values'] as Map<String, Object>,
            'framesPerSecond': null,
            'framesEncoded': 150,
            'totalEncodeTime': 0.65,
            'qualityLimitationReason': 'cpu',
          },
        };
        await Future<void>.delayed(const Duration(milliseconds: 1050));
        await request(3);
        await Future<void>.delayed(Duration.zero);
        expect(lastReply(), [
          'host-stats-reply',
          3,
          60,
          50,
          5,
          12.5,
          'cpu',
          'VideoToolbox',
          true,
        ]);
      },
    );

    test('Меняет разрешение и FPS через канал активного сеанса', () async {
      platform.gathersImmediately = true;
      platform.localType = 'answer';
      final session = await media.accept(
        'offer',
        width: 2560,
        height: 1440,
        fps: 60,
        onInput: (_) => fail('Настройки не должны попадать в управление ПК'),
        onClosed: () {},
      );
      addTearDown(session.close);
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
        'data': '["stream-profile",1,1920,1080,30]',
      });
      await Future<void>.delayed(Duration.zero);

      final parameters =
          platform.argumentsFor('rtpSenderSetParameters').last as Map;
      expect(
        parameters['parameters'],
        containsPair('degradationPreference', 'maintain-resolution'),
      );
      final encodings = parameters['parameters']['encodings'] as List;
      expect(encodings.single, containsPair('maxFramerate', 30));
      expect(encodings.single, isNot(contains('minBitrate')));
      expect(
        encodings.single,
        containsPair('scaleResolutionDownBy', closeTo(4 / 3, 0.0001)),
      );
      expect(platform.argumentsFor('dataChannelSend'), [
        containsPair('data', '["stream-profile-ack",1,1920,1080,30]'),
      ]);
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
      'Захватывает выбранный экран macOS с заданным FPS и минимумом битрейта',
      () async {
        final previousTarget = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = previousTarget);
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
        expect(
          sender['parameters'],
          containsPair('degradationPreference', 'maintain-resolution'),
        );
        final encodings = sender['parameters']['encodings'] as List;
        expect(encodings.single, containsPair('minBitrate', 10000000));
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
        expect(platform.argumentsFor('dataChannelClose'), hasLength(2));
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
