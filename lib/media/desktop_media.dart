import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io'
    show
        File,
        FileMode,
        FileSystemException,
        InternetAddress,
        Platform,
        SocketException;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, PlatformException;
import 'package:flutter/widgets.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:punk_macos/punk_macos.dart';
import 'package:punk_windows/punk_windows.dart';
import 'package:stream_core/stream_core.dart';

import '../desktop/stream_diagnostics.dart';
import 'clipboard_sync.dart';
import 'direct_hevc_tcp.dart';
import 'native_hevc_wire.dart';

part 'media_client_session.dart';
part 'media_host_session.dart';
part 'media_peer.dart';
part 'media_diagnostics.dart';
part 'native_hevc_session.dart';

/// Идентификатор источника WebRTC и размеры захвата в физических пикселях.
typedef ScreenCaptureSource = ({String sourceId, int width, int height});

/// Адаптер трансляции экрана и передачи ввода по локальной сети.
class DesktopMedia {
  const DesktopMedia({
    this.screen,
    this.preferHevc = false,
    this.preferredVideoCodec,
  });

  /// При отсутствии выбранного источника доступен захват единственного экрана.
  final ScreenCaptureSource? screen;
  final bool preferHevc;
  final String? preferredVideoCodec;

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
    InternetAddress? directTcpAddress,
  }) async {
    RangeError.checkValueInInterval(width, 1, 16384, 'width');
    RangeError.checkValueInInterval(height, 1, 16384, 'height');
    RangeError.checkValueInInterval(fps, 1, 240, 'fps');
    if (_nativeHevcLine.hasMatch(offer)) {
      return _acceptNativeHevc(
        offer,
        (width: width, height: height, fps: fps),
        onInput,
        onClosed,
        directTcpAddress,
      );
    }
    if (fps > 60) {
      throw const FormatException('Для 90 или 120 FPS нужен нативный HEVC');
    }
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
        release: capture.dispose,
        answer: answer,
        onInput: onInput,
        onClosed: onClosed,
        screen: display,
        tune: display == null
            ? null
            : (profile) => _fitEncoding(sender, display, profile),
      );
    } catch (error, stack) {
      await _disposeAfterSetupError(peer, capture?.dispose);
      Error.throwWithStackTrace(error, stack);
    }
  }

  Future<MediaHostSession> _acceptNativeHevc(
    String offer,
    StreamProfile requested,
    void Function(String) onInput,
    VoidCallback onClosed,
    InternetAddress? directTcpAddress,
  ) async {
    final display = screen;
    if (defaultTargetPlatform != TargetPlatform.macOS || display == null) {
      throw UnsupportedError('Нативный HEVC требует хост macOS');
    }
    final profile = encodingProfileForDesktop(requested, (
      width: display.width,
      height: display.height,
    ));
    if (!isValidStreamProfile(profile) ||
        profile.width < 320 ||
        profile.height < 240) {
      throw const FormatException('Некорректный профиль нативного HEVC');
    }
    final peer = await _createPeer();
    DirectHevcTcpServer? tcpServer;
    try {
      if (directTcpAddress != null && _directHevcTcpLine.hasMatch(offer)) {
        try {
          tcpServer = await DirectHevcTcpServer.bind(directTcpAddress);
        } on SocketException {
          // Use the HEVC data channel if this interface cannot listen.
        }
      }
      await peer.setRemoteDescription(
        RTCSessionDescription(_stripNativeHevcLines(offer), 'offer'),
      );
      final answer = await _gatherLocalDescription(
        peer,
        await peer.createAnswer(),
        tcpOnly: _offersOnlyTcpCandidates(offer),
      );
      late final MediaHostSession session;
      final sender = _NativeHevcSender(display, profile, (error, stack) {
        if (session._connection.isOpen) {
          _reportMediaError(error, stack, 'Захват и передача нативного HEVC');
          session._connection.connectionLost();
        }
      }, tcpServer: tcpServer);
      session = MediaHostSession._(
        peer: peer,
        release: sender.close,
        nativeHevc: sender,
        answer: _addNativeHevcLine(
          answer,
          profile,
          directTcp: tcpServer != null,
        ),
        onInput: onInput,
        onClosed: onClosed,
        screen: display,
      );
      return session;
    } catch (error, stack) {
      await _disposeAfterSetupError(peer, tcpServer?.close);
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// Готовит поверхность просмотра и предложение для согласования сеанса
  Future<MediaClientSession> openClient({
    required void Function() onClosed,
    bool nativeHevc = false,
    bool tcpOnly = false,
    String? localLanAddress,
    String? remoteLanAddress,
    InternetAddress? directTcpAddress,
  }) async {
    if (nativeHevc && defaultTargetPlatform != TargetPlatform.windows) {
      throw UnsupportedError('Нативный зритель HEVC требует Windows');
    }
    if (directTcpAddress != null && !nativeHevc) {
      throw ArgumentError('Прямой TCP требует нативного HEVC.');
    }
    if ((localLanAddress == null) != (remoteLanAddress == null)) {
      throw ArgumentError('Для прямого LAN-подключения укажите оба адреса.');
    }
    final lanAddresses = localLanAddress != null && remoteLanAddress != null
        ? (local: localLanAddress, remote: remoteLanAddress)
        : null;
    final peer = await _createPeer();
    final renderer = nativeHevc ? null : RTCVideoRenderer();
    try {
      if (renderer != null) {
        await renderer.initialize();
        final videoReceiver = await peer.addTransceiver(
          kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
          init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
        );
        await _preferVideoCodecs(videoReceiver);
      }
      final input = await peer.createDataChannel(
        _inputLabel,
        RTCDataChannelInit(),
      );
      final clipboard = await peer.createDataChannel(
        ClipboardSync.label,
        RTCDataChannelInit()..ordered = true,
      );
      final nativeVideo = nativeHevc
          ? await peer.createDataChannel(
              _nativeHevcLabel,
              RTCDataChannelInit()
                ..ordered = true
                ..maxRetransmits = 0,
            )
          : null;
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
        clipboard: clipboard,
        offer: nativeHevc
            ? _addNativeHevcLine(
                offer,
                null,
                directTcp: directTcpAddress != null,
              )
            : offer,
        nativeVideo: nativeVideo,
        directTcpAddress: directTcpAddress,
        tcpOnly: tcpOnly,
        lanAddresses: lanAddresses,
        onClosed: onClosed,
      );
    } catch (error, stack) {
      await _disposeAfterSetupError(peer, renderer?.dispose);
      Error.throwWithStackTrace(error, stack);
    }
  }

  Future<RTCPeerConnection> _createPeer() async {
    const adaptivePlayout = bool.fromEnvironment('PUNK_ADAPTIVE_PLAYOUT');
    final lowLatency =
        !adaptivePlayout &&
        Platform.environment['PUNK_ADAPTIVE_PLAYOUT'] != '1' &&
        defaultTargetPlatform == TargetPlatform.windows;
    await WebRTC.initialize(
      options: lowLatency ? {'zeroPlayoutDelay': true} : null,
    );
    return createPeerConnection({
      'iceServers': <Object>[],
      'sdpSemantics': 'unified-plan',
      'bundlePolicy': 'max-bundle',
    });
  }

  Future<void> _preferVideoCodecs(RTCRtpTransceiver transceiver) async {
    // У Windows RTP-трансивер доступен по ID до создания SDP. Порядок
    // кодеков в предложении зрителя задаёт предпочтение для отправителя.
    if (defaultTargetPlatform != TargetPlatform.windows ||
        transceiver.transceiverId.isEmpty) {
      return;
    }
    try {
      final capabilities = await getRtpReceiverCapabilities('video');
      final codecs = capabilities.codecs ?? const <RTCRtpCodecCapability>[];
      final requested = switch (preferredVideoCodec?.trim().toLowerCase()) {
        'hevc' => 'h265',
        final codec? => codec,
        null => preferHevc ? 'h265' : 'h264',
      };
      Iterable<RTCRtpCodecCapability> matching(String name) => codecs.where(
        (codec) => codec.mimeType.toLowerCase() == 'video/$name',
      );
      final h264 = matching('h264');
      final preferred = <RTCRtpCodecCapability>{
        if (requested == 'h264-high') ...h264.where(_h264HighProfile),
        if (requested != 'h264' && requested != 'h264-high')
          ...matching(requested),
        ...h264,
      };
      if (preferred.isEmpty) return;
      await transceiver.setCodecPreferences([
        ...preferred,
        ...codecs.where((codec) => !preferred.contains(codec)),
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
    const useMacBitrateFloor = bool.fromEnvironment(
      'PUNK_MACOS_VIDEO_BITRATE_FLOOR',
      defaultValue: true,
    );
    final minimumBitrate =
        useMacBitrateFloor && defaultTargetPlatform == TargetPlatform.macOS
        ? 10000000
        : null;
    // Нативный плагин представляет ряд незаданных параметров нулями
    // Передаём только нужные изменения, чтобы сохранить значения кодировщика
    final limits = RTCRtpParameters(
      degradationPreference: RTCDegradationPreference.MAINTAIN_RESOLUTION,
      encodings: [
        for (final encoding in encodings)
          RTCRtpEncoding(
            active: encoding.active,
            priority: encoding.priority,
            minBitrate: minimumBitrate,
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

final _h264HighProfileId = RegExp(
  r'(?:^|;)\s*profile-level-id=64[0-9a-f]{4}(?:;|$)',
  caseSensitive: false,
);

bool _h264HighProfile(RTCRtpCodecCapability codec) =>
    _h264HighProfileId.hasMatch(codec.sdpFmtpLine ?? '');

const _tuneProfile = 'stream-profile';
const _tuneAck = 'stream-profile-ack';
const _desktopGeometry = 'stream-desktop';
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
