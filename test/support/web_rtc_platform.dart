import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final class WebRtcPlatform {
  WebRtcPlatform(this.messenger);

  static const _methods = MethodChannel('FlutterWebRTC.Method');
  static const _codec = StandardMethodCodec();
  static const _peerEvents = 'FlutterWebRTC/peerConnectionEventtestPeer';
  static const _inputEvents = 'FlutterWebRTC/dataChannelEventtestPeertestInput';
  static const _track = <String, Object>{'id': 'testTrack', 'label': 'testTrack', 'kind': 'video', 'enabled': true};
  static const _rtpParameters = <String, Object>{
    'codecs': <Object>[],
    'headerExtensions': <Object>[],
    'rtcp': {'reducedSize': true},
    'encodings': [
      {'active': true},
    ],
  };
  static const _sender = <String, Object>{'senderId': 'testSender', 'track': _track, 'ownsTrack': false, 'rtpParameters': _rtpParameters};

  final TestDefaultBinaryMessenger messenger;
  final calls = <MethodCall>[];
  final gatheringRequested = Completer<void>();
  final disposalStarted = Completer<void>();
  Completer<void>? releaseDisposal;
  bool gathersImmediately = false;
  bool failsToAnswer = false;
  bool failsToSetCodecs = false;
  List<int> screenIds = [0, 2];
  List<Map<String, Object>> receiverCodecs = [];
  List<Map<String, Object>> stats = [];
  String localType = 'offer';
  String localSdp = 'v=0\r\na=candidate:test\r\n';
  void Function(String)? onDataSent;

  void install() {
    messenger.setMockMethodCallHandler(_methods, _handle);
    for (final name in [_peerEvents, _inputEvents, 'FlutterWebRTC.Event', 'FlutterWebRTC/Texture1']) {
      messenger.setMockMethodCallHandler(MethodChannel(name), (_) async => null);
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
      'createDataChannel' when (call.arguments as Map)['label'] == 'clipboard-text-v1' => {'id': 1, 'flutterId': 'testClipboard'},
      'createDataChannel' => {'id': 0, 'flutterId': 'testInput'},
      'addTransceiver' => {
        'transceiverId': 'testReceiverTransceiver',
        'direction': 'recvonly',
        'sender': _sender,
        'receiver': {'receiverId': 'testReceiver', 'track': _track, 'rtpParameters': _rtpParameters},
      },
      'getRtpReceiverCapabilities' => {'codecs': receiverCodecs, 'headerExtensions': <Object>[], 'fecMechanisms': <Object>[]},
      'setCodecPreferences' when failsToSetCodecs => throw PlatformException(code: 'unsupported'),
      'getDesktopSources' => {
        'sources': [
          for (final index in screenIds)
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
      'createAnswer' when failsToAnswer => throw PlatformException(code: 'test'),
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

  Future<void> peerEvent(Map<String, Object> event) => _event(_peerEvents, event);

  Future<void> inputEvent(Map<String, Object> event) => _event(_inputEvents, event);

  Future<void> videoStreamAdded() => peerEvent({
    'event': 'onAddStream',
    'streamId': 'testRemote',
    'audioTracks': <Object>[],
    'videoTracks': [_track],
  });

  Future<void> videoSizeChanged(int width, int height) =>
      _event('FlutterWebRTC/Texture1', {'event': 'didTextureChangeVideoSize', 'width': width, 'height': height});

  Future<void> _event(String channel, Map<String, Object> event) {
    return messenger.handlePlatformMessage(channel, _codec.encodeSuccessEnvelope(event), (_) {});
  }

  List<dynamic> argumentsFor(String name) => [
    for (final call in calls)
      if (call.method == name) call.arguments,
  ];
}
