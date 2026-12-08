import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:stream_core/stream_core.dart';

import '../desktop/stream_diagnostics.dart';

part 'media_client_session.dart';
part 'media_host_session.dart';
part 'media_peer.dart';
part 'media_diagnostics.dart';

/// Идентификатор источника WebRTC и размеры захвата в физических пикселях.
typedef ScreenCaptureSource = ({String sourceId, int width, int height});

/// Адаптер трансляции экрана и передачи ввода по локальной сети.
class DesktopMedia {
  const DesktopMedia({this.screen});

  /// При отсутствии выбранного источника доступен захват единственного экрана.
  final ScreenCaptureSource? screen;

  /// Принимает предложение авторизованного клиента и захватывает экран
  ///
  /// Размеры ограничивают область видеопотока в пикселях с сохранением пропорций
  /// при известной геометрии экрана. [fps] задаёт верхний предел кадров в секунду
  Future<MediaHostSession> accept(
    String offer, {
    required int width,
    required int height,
    required int fps,
    required void Function(String) onInput,
    required void Function() onClosed,
  }) async {
    RangeError.checkValueInInterval(width, 1, 16384, 'width');
    RangeError.checkValueInInterval(height, 1, 16384, 'height');
    RangeError.checkValueInInterval(fps, 1, 240, 'fps');
    final peer = await _createPeer();
    MediaStream? capture;
    try {
      await peer.setRemoteDescription(RTCSessionDescription(offer, 'offer'));
      final display = screen;
      final sourceId = await _screenSourceId(display?.sourceId);
      capture = await navigator.mediaDevices.getDisplayMedia({
        'audio': false,
        'video': {
          'deviceId': {'exact': sourceId},
          'mandatory': {'frameRate': math.max(60, fps).toDouble()},
        },
      });
      final track = capture.getVideoTracks().single;
      final sender = await peer.addTrack(track, capture);
      if (display != null) {
        await _fitEncoding(sender, display, (
          width: width,
          height: height,
          fps: fps,
        ));
      }

      final answer = await _gatherLocalDescription(
        peer,
        await peer.createAnswer(),
        tcpOnly: _offersOnlyTcpCandidates(offer),
      );
      return MediaHostSession._(
        peer: peer,
        capture: capture,
        answer: answer,
        onInput: onInput,
        onClosed: onClosed,
        tune: display == null
            ? null
            : (profile) => _fitEncoding(sender, display, profile),
      );
    } catch (error, stack) {
      await _disposeAfterSetupError(peer, capture?.dispose);
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// Готовит поверхность просмотра и предложение для согласования сеанса
  Future<MediaClientSession> openClient({
    required void Function() onClosed,
    bool tcpOnly = false,
    String? localLanAddress,
    String? remoteLanAddress,
  }) async {
    if ((localLanAddress == null) != (remoteLanAddress == null)) {
      throw ArgumentError('Для прямого LAN-подключения укажите оба адреса.');
    }
    final lanAddresses = localLanAddress != null && remoteLanAddress != null
        ? (local: localLanAddress, remote: remoteLanAddress)
        : null;
    final peer = await _createPeer();
    final renderer = RTCVideoRenderer();
    try {
      await renderer.initialize();
      final videoReceiver = await peer.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
      await _preferH264(videoReceiver);
      final input = await peer.createDataChannel(
        _inputLabel,
        RTCDataChannelInit(),
      );
      final offer = await _gatherLocalDescription(
        peer,
        await peer.createOffer(),
        tcpOnly: tcpOnly,
        lanAddress: lanAddresses?.local,
      );
      return MediaClientSession._(
        renderer,
        input,
        peer: peer,
        offer: offer,
        tcpOnly: tcpOnly,
        lanAddresses: lanAddresses,
        onClosed: onClosed,
      );
    } catch (error, stack) {
      await _disposeAfterSetupError(peer, renderer.dispose);
      Error.throwWithStackTrace(error, stack);
    }
  }

  Future<RTCPeerConnection> _createPeer() async {
    // Стандартный буфер WebRTC сглаживает неравномерную доставку по Wi-Fi.
    await WebRTC.initialize();
    return createPeerConnection({
      'iceServers': <Object>[],
      'sdpSemantics': 'unified-plan',
      'bundlePolicy': 'max-bundle',
    });
  }

  Future<void> _preferH264(RTCRtpTransceiver transceiver) async {
    // У Windows RTP-трансивер доступен по ID до создания SDP. Порядок
    // кодеков в предложении зрителя задаёт предпочтение для отправителя.
    if (defaultTargetPlatform != TargetPlatform.windows ||
        transceiver.transceiverId.isEmpty) {
      return;
    }
    try {
      final capabilities = await getRtpReceiverCapabilities('video');
      final codecs = capabilities.codecs ?? const <RTCRtpCodecCapability>[];
      bool isH264(RTCRtpCodecCapability codec) =>
          codec.mimeType.toLowerCase() == 'video/h264';
      final h264 = codecs.where(isH264).toList();
      if (h264.isEmpty) return;
      await transceiver.setCodecPreferences([
        ...h264,
        ...codecs.where((codec) => !isH264(codec)),
      ]);
    } catch (error) {
      debugPrint('Не удалось изменить порядок видеокодеков: $error');
    }
  }

  Future<String> _screenSourceId(String? sourceId) async {
    final screens = await desktopCapturer.getSources(
      types: [SourceType.Screen],
    );
    if (screens.isEmpty) {
      throw StateError('Нет доступных экранов для захвата');
    }
    if (sourceId == null && screens.length == 1) {
      return screens.single.id;
    }
    for (final screen in screens) {
      if (screen.id == sourceId) {
        return screen.id;
      }
    }
    throw StateError('Основной экран недоступен для захвата');
  }

  Future<void> _limitEncoding(
    RTCRtpSender sender, {
    required double scale,
    required int fps,
  }) async {
    final parameters = sender.parameters;
    final encodings = parameters.encodings;
    if (encodings == null || encodings.isEmpty) {
      throw StateError('Кодировщик экрана не предоставил настройки потока');
    }
    // Нативный плагин представляет ряд незаданных параметров нулями
    // Передаём только нужные изменения, чтобы сохранить значения кодировщика
    final limits = RTCRtpParameters(
      degradationPreference: RTCDegradationPreference.MAINTAIN_FRAMERATE,
      encodings: [
        for (final encoding in encodings)
          RTCRtpEncoding(
            active: encoding.active,
            priority: encoding.priority,
            scaleResolutionDownBy: scale,
            maxFramerate: fps,
            numTemporalLayers: null,
          ),
      ],
    );
    if (!await sender.setParameters(limits)) {
      throw StateError('Кодировщик экрана отклонил параметры потока');
    }
  }

  Future<StreamProfile> _fitEncoding(
    RTCRtpSender sender,
    ScreenCaptureSource source,
    StreamProfile profile,
  ) async {
    final scale = math.max(
      1.0,
      math.max(source.width / profile.width, source.height / profile.height),
    );
    await _limitEncoding(sender, scale: scale, fps: profile.fps);
    return (
      width: (source.width / scale).floor(),
      height: (source.height / scale).floor(),
      fps: profile.fps,
    );
  }
}

const _tuneProfile = 'stream-profile';
const _tuneAck = 'stream-profile-ack';
const _hostStatsRequest = 'host-stats';
const _hostStatsReply = 'host-stats-reply';
const _hostStatsReplyLimit = 256;

Object? _decodeControl(String payload, {int maxLength = 128}) {
  if (payload.length > maxLength) return null;
  try {
    return jsonDecode(payload);
  } on FormatException {
    return null;
  }
}

Future<String> _gatherLocalDescription(
  RTCPeerConnection peer,
  RTCSessionDescription description, {
  bool tcpOnly = false,
  String? lanAddress,
}) async {
  final gathered = Completer<void>();
  const complete = RTCIceGatheringState.RTCIceGatheringStateComplete;
  peer.onIceGatheringState = (state) {
    if (state == complete && !gathered.isCompleted) {
      gathered.complete();
    }
  };
  try {
    await peer.setLocalDescription(description);
    if (await peer.getIceGatheringState() != complete) {
      await gathered.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => throw TimeoutException(
          'Не удалось собрать локальные ICE-кандидаты',
        ),
      );
    }
    final sdp = (await peer.getLocalDescription())?.sdp;
    if (tcpOnly || lanAddress != null) {
      return _restrictIceCandidates(
        sdp ?? '',
        tcpOnly: tcpOnly,
        lanAddress: lanAddress,
        noCandidates: lanAddress != null
            ? 'WebRTC не собрал локальные ICE-кандидаты для LAN-адреса $lanAddress.'
            : 'WebRTC не собрал локальные ICE-кандидаты TCP.',
      );
    }
    if (sdp == null || !sdp.contains('\na=candidate:')) {
      throw StateError('В описании WebRTC нет локальных ICE-кандидатов');
    }
    return sdp;
  } finally {
    peer.onIceGatheringState = null;
  }
}

final _iceCandidateLine = RegExp(
  r'^a=candidate:[^\r\n]*(?:\r\n|[\r\n]|$)',
  multiLine: true,
);
final _iceCandidateFields = RegExp(
  r'^(?:a=)?candidate:\S+[ \t]+[0-9]+[ \t]+(\S+)[ \t]+[0-9]+[ \t]+(\S+)[ \t]+[0-9]+[ \t]+typ[ \t]+\S+',
  caseSensitive: false,
);

({String protocol, String address})? _parseIceCandidate(String candidate) {
  final fields = _iceCandidateFields.firstMatch(candidate);
  if (fields == null) return null;
  return (protocol: fields[1]!.toLowerCase(), address: fields[2]!);
}

bool _offersOnlyTcpCandidates(String offer) {
  final candidates = _iceCandidateLine.allMatches(offer);
  return candidates.isNotEmpty &&
      candidates.every(
        (match) => _parseIceCandidate(match[0]!)?.protocol == 'tcp',
      );
}

String _restrictIceCandidates(
  String sdp, {
  required bool tcpOnly,
  required String? lanAddress,
  required String noCandidates,
}) {
  var foundCandidate = false;
  final filtered = sdp.replaceAllMapped(_iceCandidateLine, (match) {
    final line = match[0]!;
    final candidate = _parseIceCandidate(line);
    if (candidate == null ||
        (candidate.protocol != 'tcp' &&
            (tcpOnly || candidate.protocol != 'udp')) ||
        (lanAddress != null && candidate.address != lanAddress)) {
      return '';
    }
    foundCandidate = true;
    return line;
  });
  if (!foundCandidate) throw FormatException(noCandidates);
  return filtered;
}

Future<void> _disposeAfterSetupError(
  RTCPeerConnection peer,
  Future<void> Function()? release,
) async {
  try {
    await _disposePeer(peer, release);
  } catch (error, stack) {
    _reportMediaError(
      error,
      stack,
      'Освобождение ресурсов после ошибки WebRTC',
    );
  }
}
