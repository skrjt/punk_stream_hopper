import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

part 'media_client_session.dart';
part 'media_host_session.dart';
part 'media_peer.dart';

/// Адаптер трансляции основного экрана и передачи ввода по локальной сети
///
/// [primaryDisplay] задаёт номер устройства по Win32 и размеры в физических
/// пикселях. При отсутствии поставщика доступен захват единственного экрана
class DesktopMedia {
  const DesktopMedia({this.primaryDisplay});

  /// Запрос идентификатора и размера основного монитора перед захватом
  ///
  /// Может быть null, если устройство предоставляет единственный экран
  final Future<({String deviceName, int sourceIndex, int width, int height})>
  Function()?
  primaryDisplay;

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
      final display = await primaryDisplay?.call();
      final sourceId = await _screenSourceId(display?.sourceIndex);
      capture = await navigator.mediaDevices.getDisplayMedia({
        'audio': false,
        'video': {
          'deviceId': {'exact': sourceId},
          'mandatory': {'frameRate': fps.toDouble()},
        },
      });
      final track = capture.getVideoTracks().single;
      final sender = await peer.addTrack(track, capture);
      if (display != null) {
        final scale = math.max(
          1.0,
          math.max(display.width / width, display.height / height),
        );
        await _limitEncoding(sender, scale: scale, fps: fps);
      }

      final answer = await _gatherLocalDescription(
        peer,
        await peer.createAnswer(),
      );
      return MediaHostSession._(
        peer: peer,
        capture: capture,
        answer: answer,
        onInput: onInput,
        onClosed: onClosed,
      );
    } catch (error, stack) {
      await _disposeAfterSetupError(peer, capture?.dispose);
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// Готовит поверхность просмотра и предложение для согласования сеанса
  Future<MediaClientSession> openClient({
    required void Function() onClosed,
  }) async {
    final peer = await _createPeer();
    final renderer = RTCVideoRenderer();
    try {
      await renderer.initialize();
      await peer.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
      final input = await peer.createDataChannel(
        _inputLabel,
        RTCDataChannelInit(),
      );
      final offer = await _gatherLocalDescription(
        peer,
        await peer.createOffer(),
      );
      return MediaClientSession._(
        renderer,
        input,
        peer: peer,
        offer: offer,
        onClosed: onClosed,
      );
    } catch (error, stack) {
      await _disposeAfterSetupError(peer, renderer.dispose);
      Error.throwWithStackTrace(error, stack);
    }
  }

  Future<RTCPeerConnection> _createPeer() async {
    await WebRTC.initialize(options: {'zeroPlayoutDelay': true});
    return createPeerConnection({
      'iceServers': <Object>[],
      'sdpSemantics': 'unified-plan',
      'bundlePolicy': 'max-bundle',
    });
  }

  Future<String> _screenSourceId(int? index) async {
    final screens = await desktopCapturer.getSources(
      types: [SourceType.Screen],
    );
    if (screens.isEmpty) {
      throw StateError('Нет доступных экранов для захвата');
    }
    if (index == null && screens.length == 1) {
      return screens.single.id;
    }
    for (final screen in screens) {
      // В Windows libwebrtc использует индекс устройства из EnumDisplayDevicesW
      if (screen.id == '$index') {
        return screen.id;
      }
    }
    throw StateError('Основной экран Windows недоступен для захвата');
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
}

Future<String> _gatherLocalDescription(
  RTCPeerConnection peer,
  RTCSessionDescription description,
) async {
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
    if (sdp == null || !sdp.contains('\na=candidate:')) {
      throw StateError('В описании WebRTC нет локальных ICE-кандидатов');
    }
    return sdp;
  } finally {
    peer.onIceGatheringState = null;
  }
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
