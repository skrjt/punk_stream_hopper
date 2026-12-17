import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:punk_stream_hopper/desktop/desktop_session_controller.dart';
import 'package:punk_stream_hopper/desktop/lan_desktop_platform.dart';
import 'package:punk_stream_hopper/media/desktop_media.dart';
import 'package:stream_core/stream_core.dart';

import '../support/web_rtc_platform.dart';

final class _PreparedViewer implements RemoteDesktopPlatform<MediaDesktopClientSession> {
  _PreparedViewer(this.client);

  final MediaDesktopClientSession client;

  @override
  String get localName => 'Viewer';

  @override
  Stream<List<DiscoveredPeer>> get devices => const Stream.empty();

  @override
  HostGateway? get host => null;

  @override
  Future<MediaDesktopClientSession> connect(PairingInvitation invitation, {required VoidCallback onClosed, StreamProfile? profile}) async =>
      client;

  @override
  Future<void> close() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('$DesktopMedia', () {
    late WebRtcPlatform platform;
    late DesktopMedia media;

    setUp(() {
      platform = WebRtcPlatform(TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger);
      platform.install();
      media = const DesktopMedia(screen: (sourceId: '2', width: 2560, height: 1440));
    });

    for (final (target, lowLatency) in [(TargetPlatform.macOS, false), (TargetPlatform.windows, true), (TargetPlatform.linux, true)]) {
      test('Configures the playback buffer for ${target.name}', () async {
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

    test('Returns the offer after gathering a local candidate', () async {
      final opening = media.openClient(onClosed: () {});
      await platform.gatheringRequested.future;

      expect(platform.argumentsFor('getLocalDescription'), isEmpty);

      await platform.peerEvent({'event': 'iceGatheringState', 'state': 'complete'});
      final session = await opening;

      expect(session.offer, contains('a=candidate:'));
      await session.close();
    });

    group('ICE over TCP', () {
      const udp = 'a=candidate:tcp 1 UDP 2122260223 192.168.0.2 53729 typ host';
      const tcp = 'a=candidate:2 1 TcP 1518280447 192.168.0.2 9 typ host tcptype active';
      const mediaLine = 'm=video 53729 UDP/TLS/RTP/SAVPF 96';
      const mixed = 'v=0\r\n$mediaLine\r\n$udp\r\n$tcp\r\na=end-of-candidates';
      const filtered = 'v=0\r\n$mediaLine\r\n$tcp\r\na=end-of-candidates';
      const onlyUdp = 'v=0\n$udp';
      const onlyTcp = 'v=0\n$tcp';

      setUp(() {
        platform.gathersImmediately = true;
        platform.localSdp = mixed;
      });

      test('Filters the offer and incoming answer by protocol in experimental mode', () async {
        final session = await media.openClient(onClosed: () {}, tcpOnly: true);
        addTearDown(session.close);
        expect(session.offer, filtered);

        await session.complete('v=0\n$udp\n$tcp');
        expect(platform.argumentsFor('setRemoteDescription'), [
          containsPair('description', {'type': 'answer', 'sdp': onlyTcp}),
        ]);
      });

      test('Preserves UDP and TCP in the original SDP by default', () async {
        final session = await media.openClient(onClosed: () {});
        addTearDown(session.close);
        expect(session.offer, mixed);

        await session.complete(mixed);
        expect(platform.argumentsFor('setRemoteDescription'), [
          containsPair('description', {'type': 'answer', 'sdp': mixed}),
        ]);
      });

      for (final (offer, answer) in [(onlyTcp, filtered), (mixed, mixed)]) {
        test(offer == onlyTcp ? 'Host excludes UDP' : 'Host retains UDP', () async {
          platform.localType = 'answer';
          final session = await media.accept(offer, width: 1920, height: 1080, fps: 60, onInput: (_) {}, onClosed: () {});
          addTearDown(session.close);
          expect(session.answer, answer);
          expect(platform.argumentsFor('setRemoteDescription'), [
            containsPair('description', {'type': 'offer', 'sdp': offer}),
          ]);
        });
      }

      test('Reports absent local TCP candidates', () async {
        platform.localSdp = onlyUdp;
        await expectLater(
          media.openClient(onClosed: () {}, tcpOnly: true),
          throwsA(isA<FormatException>().having((error) => error.message, 'message', contains('TCP'))),
        );
        expect(platform.argumentsFor('peerConnectionClose'), hasLength(1));
        expect(platform.argumentsFor('videoRendererDispose'), hasLength(1));
      });

      test('Keeps answers without TCP out of native WebRTC', () async {
        final session = await media.openClient(onClosed: () {}, tcpOnly: true);
        addTearDown(session.close);
        await expectLater(
          session.complete(onlyUdp),
          throwsA(isA<FormatException>().having((error) => error.message, 'message', contains('TCP'))),
        );
        expect(platform.argumentsFor('setRemoteDescription'), isEmpty);
      });
    });

    group('ICE with pinned LAN addresses', () {
      const local = '192.168.0.2';
      const remote = '192.168.0.3';
      const localUdp = 'a=candidate:1 1 UDP 2122260223 $local 53729 typ host';
      const localTcp = 'a=candidate:2 1 TCP 1518280447 $local 9 typ host tcptype active';
      const remoteUdp = 'a=candidate:3 1 UDP 2122260223 $remote 53730 typ host';
      const remoteTcp = 'a=candidate:4 1 TCP 1518280447 $remote 9 typ host tcptype active';
      const otherUdp = 'a=candidate:5 1 UDP 2122260223 192.168.0.20 53731 typ host';
      const vpnTcp = 'a=candidate:6 1 TCP 1518280447 10.0.0.8 9 typ host tcptype active';
      const relatedUdp = 'a=candidate:7 1 UDP 2122260223 10.0.0.8 53731 typ srflx raddr $local rport 53729';

      setUp(() {
        platform.gathersImmediately = true;
        platform.localSdp =
            'v=0\r\n$otherUdp\r\n$localUdp\r\n$vpnTcp\r\n'
            '$relatedUdp\r\n$localTcp\r\na=end-of-candidates';
      });

      Future<MediaClientSession> open({bool tcpOnly = false, VoidCallback? onClosed}) =>
          media.openClient(onClosed: onClosed ?? () {}, tcpOnly: tcpOnly, localLanAddress: local, remoteLanAddress: remote);

      for (final tcpOnly in [false, true]) {
        test(tcpOnly ? 'Applies LAN and TCP restrictions together' : 'LAN retains UDP and TCP', () async {
          final session = await open(tcpOnly: tcpOnly);
          addTearDown(session.close);
          expect(
            session.offer,
            tcpOnly ? 'v=0\r\n$localTcp\r\na=end-of-candidates' : 'v=0\r\n$localUdp\r\n$localTcp\r\na=end-of-candidates',
          );

          await session.complete('v=0\n$vpnTcp\n$remoteTcp\n$remoteUdp');
          expect(platform.argumentsFor('setRemoteDescription'), [
            containsPair('description', {'type': 'answer', 'sdp': tcpOnly ? 'v=0\n$remoteTcp\n' : 'v=0\n$remoteTcp\n$remoteUdp'}),
          ]);
        });
      }

      test('Pinning requires both addresses', () async {
        await expectLater(media.openClient(onClosed: () {}, localLanAddress: local), throwsArgumentError);
        expect(platform.argumentsFor('createPeerConnection'), isEmpty);
      });

      test('Rejects substitutes when the exact candidate is absent', () async {
        final session = await open();
        addTearDown(session.close);
        await expectLater(
          session.complete('v=0\n$vpnTcp\n$otherUdp'),
          throwsA(isA<FormatException>().having((error) => error.message, 'message', contains(remote))),
        );
        expect(platform.argumentsFor('setRemoteDescription'), isEmpty);
      });

      test('Rejects alternate local addresses when creating an offer', () async {
        platform.localSdp = 'v=0\n$vpnTcp\n$otherUdp';
        await expectLater(open(), throwsA(isA<FormatException>().having((error) => error.message, 'message', contains(local))));
        expect(platform.argumentsFor('peerConnectionClose'), hasLength(1));
      });

      Future<void> reportSelectedPair(String localCandidate, String remoteCandidate) => platform.peerEvent({
        'event': 'onSelectedCandidatePairChanged',
        'local': {'candidate': localCandidate.substring(2)},
        'remote': {'candidate': remoteCandidate.substring(2)},
      });

      Future<void> showFirstFrame() async {
        await platform.videoStreamAdded();
        await platform.videoSizeChanged(1920, 1080);
        await platform.inputEvent({'event': 'dataChannelStateChanged', 'id': 0, 'state': 'open'});
      }

      test('Confirms the exact pair and closes the session if ICE switches routes', () async {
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
      });

      test('Checks selected candidate addresses in stats when the event is absent', () async {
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
            'values': {'state': 'succeeded', 'nominated': true, 'localCandidateId': 'local', 'remoteCandidateId': 'remote'},
          },
        ];
        final session = await open();
        addTearDown(session.close);
        await session.complete('v=0\n$remoteUdp');
        await showFirstFrame();
        await expectLater(
          session.waitUntilReady(),
          throwsA(isA<FormatException>().having((error) => error.message, 'message', contains('LAN'))),
        );
      });
    });

    group('Desktop codec preferences', () {
      const vp8 = {'mimeType': 'video/VP8', 'clockRate': 90000};
      const h264Baseline = {'mimeType': 'video/H264', 'clockRate': 90000, 'sdpFmtpLine': 'packetization-mode=1;profile-level-id=42e01f'};
      const h264High = {'mimeType': 'video/H264', 'clockRate': 90000, 'sdpFmtpLine': 'packetization-mode=1;profile-level-id=640c1f'};
      const rtx = {'mimeType': 'video/rtx', 'clockRate': 90000};
      const hevc = {'mimeType': 'video/H265', 'clockRate': 90000};
      const vp9 = {'mimeType': 'video/VP9', 'clockRate': 90000};

      setUp(() {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        platform.gathersImmediately = true;
      });
      tearDown(() => debugDefaultTargetPlatformOverride = null);

      for (final target in [TargetPlatform.windows, TargetPlatform.linux]) {
        test('Offers H.264 first and retains other capabilities on ${target.name}', () async {
          debugDefaultTargetPlatformOverride = target;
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
          expect(methods.indexOf('setCodecPreferences'), lessThan(methods.indexOf('createOffer')));
        });
      }

      test('Uses the default order without H.264', () async {
        platform.receiverCodecs = [vp8, rtx];
        final session = await media.openClient(onClosed: () {});
        addTearDown(session.close);

        expect(session.offer, contains('a=candidate:'));
        expect(platform.argumentsFor('setCodecPreferences'), isEmpty);
      });

      test('Prefers HEVC while retaining H.264 compatibility', () async {
        platform.receiverCodecs = [vp8, h264Baseline, hevc, rtx];
        final session = await const DesktopMedia(preferHevc: true).openClient(onClosed: () {});
        addTearDown(session.close);

        expect(platform.argumentsFor('setCodecPreferences'), [
          containsPair('codecs', [hevc, h264Baseline, vp8, rtx]),
        ]);
      });

      test('Falls back to H.264 without HEVC', () async {
        platform.receiverCodecs = [vp8, h264Baseline, rtx];
        final session = await const DesktopMedia(preferHevc: true).openClient(onClosed: () {});
        addTearDown(session.close);

        expect(platform.argumentsFor('setCodecPreferences'), [
          containsPair('codecs', [h264Baseline, vp8, rtx]),
        ]);
      });

      test('Prefers requested VP9 and keeps H.264 in the offer', () async {
        platform.receiverCodecs = [vp8, h264Baseline, vp9, rtx];
        final session = await const DesktopMedia(preferredVideoCodec: 'VP9').openClient(onClosed: () {});
        addTearDown(session.close);

        expect(platform.argumentsFor('setCodecPreferences'), [
          containsPair('codecs', [vp9, h264Baseline, vp8, rtx]),
        ]);
      });

      test('Continues negotiation after a native API error', () async {
        platform
          ..receiverCodecs = [vp8, h264Baseline]
          ..failsToSetCodecs = true;
        final session = await media.openClient(onClosed: () {});
        addTearDown(session.close);

        expect(platform.argumentsFor('setCodecPreferences'), hasLength(1));
        expect(session.offer, contains('a=candidate:'));
      });

      test('Prefers H.264 High while retaining other profiles', () async {
        platform.receiverCodecs = [vp8, h264Baseline, h264High, rtx];
        final session = await const DesktopMedia(preferredVideoCodec: 'H264-High').openClient(onClosed: () {});
        addTearDown(session.close);

        expect(platform.argumentsFor('setCodecPreferences'), [
          containsPair('codecs', [h264High, h264Baseline, vp8, rtx]),
        ]);
      });
    });

    test('Releases resources when there are no local candidates', () async {
      platform.gathersImmediately = true;
      platform.localSdp = 'v=0\r\n';

      await expectLater(media.openClient(onClosed: () {}), throwsA(isA<StateError>()));

      expect(platform.argumentsFor('videoRendererDispose'), hasLength(1));
      expect(platform.argumentsFor('peerConnectionClose'), hasLength(1));
    });

    test('Sends input after the reliable channel opens', () async {
      platform.gathersImmediately = true;
      final session = await media.openClient(onClosed: () {});
      await session.complete('answer');

      session.sendInput('too early');
      await platform.inputEvent({'event': 'dataChannelStateChanged', 'id': 0, 'state': 'open'});
      session.sendInput('key down');
      session.sendInput('key up');
      await session.close();

      final channels = platform.argumentsFor('createDataChannel').cast<Map>();
      final channel = channels.singleWhere((value) => value['label'] == 'input');
      final clipboard = channels.singleWhere((value) => value['label'] == 'clipboard-text-v1');
      expect(channel['dataChannelDict'], containsPair('ordered', true));
      expect(channel['dataChannelDict'], isNot(contains('maxRetransmits')));
      expect(clipboard['dataChannelDict'], containsPair('ordered', true));
      expect(platform.argumentsFor('dataChannelSend'), [containsPair('data', 'key down'), containsPair('data', 'key up')]);
    });

    test('Waits for input readiness after the first frame', () async {
      platform.gathersImmediately = true;
      final session = await media.openClient(onClosed: () {});
      var returned = false;
      final waiting = session.waitUntilReady().then((_) => returned = true);

      await platform.videoStreamAdded();
      await platform.videoSizeChanged(1920, 1080);
      final returnedBeforeInput = returned;
      await platform.inputEvent({'event': 'dataChannelStateChanged', 'id': 0, 'state': 'open'});
      await waiting;
      await session.close();

      expect(returnedBeforeInput, isFalse);
      expect(returned, isTrue);
    });

    test('Bounds the wait for the first image', () async {
      platform.gathersImmediately = true;
      final session = await media.openClient(onClosed: () {});

      await expectLater(session.waitUntilReady(timeout: Duration.zero), throwsA(isA<TimeoutException>()));
      await session.close();
    });

    test('Restores viewer quality on focus gain', () async {
      platform.gathersImmediately = true;
      final session = await media.openClient(onClosed: () {});
      final client = MediaDesktopClientSession(session, (width: 3440, height: 1440));
      final controller = DesktopSessionController(platform: _PreparedViewer(client), fullscreen: (_) async {});
      addTearDown(() async {
        await controller.shutdown();
        controller.dispose();
      });
      await platform.inputEvent({'event': 'dataChannelStateChanged', 'id': 0, 'state': 'open'});
      final invite = PairingInvitation.create(address: '127.0.0.1', port: 54321);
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
      expect(await iterator.moveNext().timeout(const Duration(seconds: 2)), isTrue);
      final background = iterator.current;
      expect(background.last, 15);
      expect((background[2] as int) * (background[3] as int), lessThanOrEqualTo(1280 * 720));

      controller.setViewerActive(true);
      await acknowledge(background);
      expect(await iterator.moveNext().timeout(const Duration(seconds: 2)), isTrue);
      final restored = iterator.current;
      final expected = client.encodingProfile(selected);
      expect(restored.skip(2), [expected.width, expected.height, expected.fps]);
      expect(controller.requestedStreamProfile, selected);
      await acknowledge(restored);
    });

    test('Shows decoded stream and selected ICE route statistics', () async {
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
            'totalProcessingDelay': 1.4,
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
          'values': {'currentRoundTripTime': 0.04, 'localCandidateId': 'local', 'remoteCandidateId': 'remote'},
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
      await platform.inputEvent({'event': 'dataChannelStateChanged', 'id': 0, 'state': 'open'});
      await session.waitUntilReady();
      await Future<void>.delayed(Duration.zero);

      final measured = session.streamDiagnostics.value!;
      expect((measured.width, measured.height, measured.fps), (2560, 1440, 58.0));
      expect(measured.jitterMs, 35);
      expect(measured.roundTripMs, 40);
      expect(measured.candidateProtocol, 'UDP');
      expect(measured.codec, 'H.264');
      expect(measured.jitterBufferMs, isNull);
      expect(measured.averageDecodeMs, isNull);
      expect(measured.receiverProcessingMs, isNull);
      expect(measured.decoderImplementation, 'D3D11');
      expect(measured.host, isNull);

      final updated = Completer<void>();
      session.streamDiagnostics.addListener(() {
        if (session.streamDiagnostics.value?.droppedFrames != null && !updated.isCompleted) {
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
          'totalProcessingDelay': 2.1,
          'keyFramesDecoded': 2,
          'freezeCount': 4,
          'jitterBufferDelay': 2.6,
          'jitterBufferEmittedCount': 120,
        },
      };
      await updated.future.timeout(const Duration(seconds: 4));
      expect(session.streamDiagnostics.value!.jitterBufferMs, closeTo(30, 0.01));
      expect(session.streamDiagnostics.value!.droppedFrames, 3);
      expect(session.streamDiagnostics.value!.averageDecodeMs, closeTo(4, 0.01));
      expect(session.streamDiagnostics.value!.receiverProcessingMs, closeTo(35, 0.01));
      expect(session.streamDiagnostics.value!.frameDeliveryMs, isNull);
      expect(session.streamDiagnostics.value!.keyFramesDecoded, 1);
      expect(session.streamDiagnostics.value!.freezeCount, 1);
    });

    test('Shows selected TCP pair and RTT without video track statistics', () async {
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
          'values': {'nominated': true, 'state': 'succeeded', 'remoteCandidateId': 'selected', 'currentRoundTripTime': '0.0025'},
        },
      ];
      final session = await media.openClient(onClosed: () {});
      addTearDown(session.close);
      await platform.videoStreamAdded();
      await platform.videoSizeChanged(1920, 1080);
      await platform.inputEvent({'event': 'dataChannelStateChanged', 'id': 0, 'state': 'open'});
      await session.waitUntilReady();
      await Future<void>.delayed(Duration.zero);

      expect(session.streamDiagnostics.value?.candidateProtocol, 'TCP');
      expect(session.streamDiagnostics.value?.roundTripMs, 2.5);
    });

    test('Viewer accepts only replies to its own statistics request', () async {
      platform.gathersImmediately = true;
      final requested = Completer<int>();
      platform.onDataSent = (payload) {
        if (jsonDecode(payload) case ['host-stats', final int id] when !requested.isCompleted) {
          requested.complete(id);
        }
      };
      final session = await media.openClient(onClosed: () {});
      addTearDown(session.close);
      await platform.videoStreamAdded();
      await platform.videoSizeChanged(2560, 1440);
      await platform.inputEvent({'event': 'dataChannelStateChanged', 'id': 0, 'state': 'open'});
      await session.waitUntilReady();
      final id = await requested.future;

      Future<void> reply(List<Object?> values) =>
          platform.inputEvent({'event': 'dataChannelReceiveMessage', 'id': 0, 'type': 'text', 'data': jsonEncode(values)});
      await reply(['host-stats-reply', id + 1, 60, 50, 4.5, 12.5, 'cpu', 'VideoToolbox', true]);
      await reply(['host-stats-reply', id, 60, 50, 4.5, 12.5, 'cpu', 'x' * 256, true]);
      expect(session.streamDiagnostics.value?.host, isNull);

      final updated = Completer<void>();
      session.streamDiagnostics.addListener(() {
        if (session.streamDiagnostics.value?.host != null && !updated.isCompleted) {
          updated.complete();
        }
      });
      await reply(['host-stats-reply', id, 60, 50, 4.5, 12.5, 'cpu', 'VideoToolbox', true]);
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
    });

    test('Host returns video and selected outbound route statistics', () async {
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
        onInput: (_) => fail('Diagnostics must never reach input processing'),
        onClosed: () {},
      );
      addTearDown(session.close);
      await platform.peerEvent({'event': 'didOpenDataChannel', 'id': 0, 'label': 'input', 'flutterId': 'testInput'});
      Future<void> request(int id) => platform.inputEvent({
        'event': 'dataChannelReceiveMessage',
        'id': 0,
        'type': 'text',
        'data': jsonEncode(['host-stats', id]),
      });
      List<Object?> lastReply() {
        final arguments = platform.argumentsFor('dataChannelSend').last as Map;
        return jsonDecode(arguments['data'] as String) as List<Object?>;
      }

      await request(1);
      await Future<void>.delayed(Duration.zero);
      expect(lastReply(), ['host-stats-reply', 1, 60, 54, null, 12.5, 'bandwidth', 'VideoToolbox', true]);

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
      expect(lastReply(), ['host-stats-reply', 3, 60, 50, 5, 12.5, 'cpu', 'VideoToolbox', true]);
    });

    test('Changes resolution and FPS over the active session', () async {
      platform.gathersImmediately = true;
      platform.localType = 'answer';
      final session = await media.accept(
        'offer',
        width: 2560,
        height: 1440,
        fps: 60,
        onInput: (_) => fail('Settings must never reach input processing'),
        onClosed: () {},
      );
      addTearDown(session.close);
      await platform.peerEvent({'event': 'didOpenDataChannel', 'id': 0, 'label': 'input', 'flutterId': 'testInput'});
      await platform.inputEvent({
        'event': 'dataChannelReceiveMessage',
        'id': 0,
        'type': 'text',
        'data': '["stream-profile",1,1920,1080,30]',
      });
      await Future<void>.delayed(Duration.zero);

      final parameters = platform.argumentsFor('rtpSenderSetParameters').last as Map;
      expect(parameters['parameters'], containsPair('degradationPreference', 'maintain-resolution'));
      final encodings = parameters['parameters']['encodings'] as List;
      expect(encodings.single, containsPair('maxFramerate', 30));
      expect(encodings.single, isNot(contains('minBitrate')));
      expect(encodings.single, containsPair('scaleResolutionDownBy', closeTo(4 / 3, 0.0001)));
      expect(platform.argumentsFor('dataChannelSend'), [containsPair('data', '["stream-profile-ack",1,1920,1080,30]')]);
    });

    testWidgets('Shows the texture when the first frame arrives', (tester) async {
      platform.gathersImmediately = true;
      final session = (await tester.runAsync(() => media.openClient(onClosed: () {})))!;
      await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: session.buildSurface()));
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

    test('WebRTC respects the 30 FPS target even without display dimensions', () async {
      platform.screenIds = [2];
      platform.gathersImmediately = true;
      platform.localType = 'answer';
      final session = await const DesktopMedia().accept('offer', width: 1920, height: 1080, fps: 30, onInput: (_) {}, onClosed: () {});
      addTearDown(session.close);
      final sender = platform.argumentsFor('rtpSenderSetParameters').single as Map;
      final encodings = sender['parameters']['encodings'] as List;
      expect(encodings.single, containsPair('maxFramerate', 30));
    });

    test('Captures the selected Mac display with requested FPS and minimum bitrate', () async {
      final previousTarget = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = previousTarget);
      platform.gathersImmediately = true;
      platform.localType = 'answer';

      final session = await media.accept('offer', width: 1920, height: 1080, fps: 60, onInput: (_) {}, onClosed: () {});

      final arguments = platform.argumentsFor('getDisplayMedia').single as Map;
      final video = arguments['constraints']['video'] as Map;
      expect(video['deviceId'], {'exact': '2'});
      expect(video['mandatory'], containsPair('frameRate', 60.0));
      final sender = platform.argumentsFor('rtpSenderSetParameters').single as Map;
      expect(sender['parameters'], containsPair('degradationPreference', 'maintain-resolution'));
      final encodings = sender['parameters']['encodings'] as List;
      expect(encodings.single, containsPair('minBitrate', 10000000));
      expect(encodings.single, containsPair('scaleResolutionDownBy', closeTo(4 / 3, 0.0001)));
      await session.close();
    });

    test('Releases capture and connection after answer failure', () async {
      platform.failsToAnswer = true;

      await expectLater(media.accept('offer', width: 1280, height: 720, fps: 30, onInput: (_) {}, onClosed: () {}), throwsA(anything));

      expect(platform.argumentsFor('streamDispose'), hasLength(1));
      expect(platform.argumentsFor('peerConnectionDispose'), hasLength(1));
      expect(platform.argumentsFor('peerConnectionClose'), hasLength(1));
    });

    test('Closes once and reports a lost connection', () async {
      platform.gathersImmediately = true;
      platform.releaseDisposal = Completer<void>();
      var notifications = 0;
      final session = await media.openClient(onClosed: () => notifications++);

      await platform.peerEvent({'event': 'peerConnectionState', 'state': 'disconnected'});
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
    });

    test('Accepts text only from the active session channel', () async {
      platform.gathersImmediately = true;
      platform.localType = 'answer';
      final messages = <String>[];
      final session = await media.accept('offer', width: 1920, height: 1080, fps: 60, onInput: messages.add, onClosed: () {});

      await platform.peerEvent({'event': 'didOpenDataChannel', 'id': 0, 'label': 'input', 'flutterId': 'testInput'});
      await platform.inputEvent({'event': 'dataChannelReceiveMessage', 'id': 0, 'type': 'text', 'data': 'input'});
      await platform.inputEvent({'event': 'dataChannelReceiveMessage', 'id': 0, 'type': 'binary', 'data': Uint8List(0)});
      await session.close();
      await platform.inputEvent({'event': 'dataChannelReceiveMessage', 'id': 0, 'type': 'text', 'data': 'late'});

      expect(messages, ['input']);
    });
  });
}
