import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io' show File, FileMode, FileSystemException, InternetAddress, Platform, SocketException;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData, MissingPluginException, PlatformException;
import 'package:flutter/widgets.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:stream_core/stream_core.dart';

import '../platform/linux_hevc_surface.dart';
import '../platform/native_hevc_controls.dart';
import 'clipboard_sync.dart';
import 'direct_hevc_tcp.dart';
import 'frame_delivery.dart';
import 'media_failure.dart';
import 'native_hevc_wire.dart';

part 'ice_candidates.dart';
part 'media_client_session.dart';
part 'media_host_session.dart';
part 'media_peer.dart';
part 'media_diagnostics.dart';
part 'native_hevc_session.dart';

/// WebRTC capture source and its dimensions in physical pixels.
typedef ScreenCaptureSource = ({String sourceId, int width, int height});

/// Negotiates desktop video and input over a local connection.
class DesktopMedia {
  const DesktopMedia({this.screen, this.preferHevc = false, this.preferredVideoCodec});

  /// Identifies H.264 High Profile in codec parameters.
  static final _h264HighProfileId = RegExp(r'(?:^|;)\s*profile-level-id=64[0-9a-f]{4}(?:;|$)', caseSensitive: false);

  /// Omitting the source allows capture only when a single screen is available.
  final ScreenCaptureSource? screen;

  /// Whether HEVC should precede H.264 without an explicit preference.
  final bool preferHevc;

  /// Optional video codec to prioritize during negotiation.
  final String? preferredVideoCodec;

  /// Platforms using the shared C++ WebRTC plugin.
  static bool get _usesDesktopCapturer => defaultTargetPlatform == TargetPlatform.windows || defaultTargetPlatform == TargetPlatform.linux;

  /// Applies process-wide playback options before the first WebRTC call.
  static Future<void> initialize() async {
    const adaptivePlayout = bool.fromEnvironment('PUNK_ADAPTIVE_PLAYOUT');
    final lowLatency = !adaptivePlayout && Platform.environment['PUNK_ADAPTIVE_PLAYOUT'] != '1' && _usesDesktopCapturer;
    await WebRTC.initialize(options: lowLatency ? {'zeroPlayoutDelay': true} : null);
  }

  /// Accepts an authorized offer and starts screen capture.
  ///
  /// Dimensions bound the encoded image in pixels while preserving the source
  /// aspect ratio when known. [fps] is the target and ceiling for outgoing video.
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
    RangeError.checkValueInInterval(fps, 1, maxStreamFrameRate, 'fps');
    if (_HevcDescription.nativeHevc.hasMatch(offer)) {
      return _acceptNativeHevc(offer, (width: width, height: height, fps: fps), onInput, onClosed, directTcpAddress);
    }
    if (fps > 60) {
      throw const HighFrameRateException();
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
          // Keep capture ready for live quality changes. The sender limits output FPS.
          'mandatory': {'frameRate': display == null ? fps.toDouble() : 60.0},
        },
      });
      final track = capture.getVideoTracks().single;
      final sender = await peer.addTrack(track, capture);
      if (display != null) {
        await _fitEncoding(sender, display, (width: width, height: height, fps: fps));
      } else {
        // Source dimensions are optional, but the negotiated frame rate is not.
        await _limitEncoding(sender, scale: 1, fps: fps);
      }

      final answer = await _IceCandidates.gather(peer, await peer.createAnswer(), tcpOnly: _IceCandidates.offersOnlyTcp(offer));
      return MediaHostSession._(
        peer: peer,
        release: capture.dispose,
        answer: answer,
        onInput: onInput,
        onClosed: onClosed,
        screen: display,
        tune: display == null ? null : (profile) => _fitEncoding(sender, display, profile),
      );
    } catch (error, stack) {
      await _MediaPeer.disposeAfterSetupError(peer, capture?.dispose);
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// Negotiates encoded display capture with a data channel fallback.
  Future<MediaHostSession> _acceptNativeHevc(
    String offer,
    StreamProfile requested,
    void Function(String) onInput,
    VoidCallback onClosed,
    InternetAddress? directTcpAddress,
  ) async {
    final display = screen;
    final capture = NativeHevcCapture.current;
    if (capture == null || display == null) {
      throw UnsupportedError('Native HEVC capture unavailable');
    }
    final profile = StreamGeometry.forDesktop(requested, (width: display.width, height: display.height));
    if (!StreamGeometry.isValidProfile(profile) || profile.width < 320 || profile.height < 240) {
      throw const FormatException('Invalid native HEVC profile');
    }
    final peer = await _createPeer();
    DirectHevcTcpServer? tcpServer;
    try {
      if (directTcpAddress != null && _HevcDescription.directTcp.hasMatch(offer)) {
        try {
          tcpServer = await DirectHevcTcpServer.bind(directTcpAddress);
        } on SocketException {
          // Use the HEVC data channel if this interface cannot listen.
        }
      }
      await peer.setRemoteDescription(RTCSessionDescription(_HevcDescription.strip(offer), 'offer'));
      final answer = await _IceCandidates.gather(peer, await peer.createAnswer(), tcpOnly: _IceCandidates.offersOnlyTcp(offer));
      late final MediaHostSession session;
      final sender = _NativeHevcSender(capture, display, profile, (error, stack) {
        if (session._connection.isOpen) {
          _MediaPeer.reportError(error, stack, 'Capturing and sending native HEVC');
          session._connection.connectionLost();
        }
      }, tcpServer: tcpServer);
      session = MediaHostSession._(
        peer: peer,
        release: sender.close,
        nativeHevc: sender,
        answer: _HevcDescription.append(answer, profile, directTcp: tcpServer != null),
        onInput: onInput,
        onClosed: onClosed,
        screen: display,
      );
      return session;
    } catch (error, stack) {
      await _MediaPeer.disposeAfterSetupError(peer, tcpServer?.close);
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// Prepares a viewing surface and an offer for session negotiation.
  Future<MediaClientSession> openClient({
    required void Function() onClosed,
    bool nativeHevc = false,
    bool tcpOnly = false,
    String? localLanAddress,
    String? remoteLanAddress,
    InternetAddress? directTcpAddress,
  }) async {
    if (nativeHevc && NativeHevcDecoder.current == null) {
      throw UnsupportedError('Native HEVC decoding unavailable');
    }
    if (directTcpAddress != null && !nativeHevc) {
      throw ArgumentError('Direct TCP requires native HEVC.');
    }
    if ((localLanAddress == null) != (remoteLanAddress == null)) {
      throw ArgumentError('Direct LAN requires both addresses.');
    }
    final lanAddresses = localLanAddress != null && remoteLanAddress != null ? (local: localLanAddress, remote: remoteLanAddress) : null;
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
      final input = await peer.createDataChannel(_inputLabel, RTCDataChannelInit());
      final clipboard = await peer.createDataChannel(ClipboardSync.label, RTCDataChannelInit()..ordered = true);
      final nativeVideo = nativeHevc
          ? await peer.createDataChannel(
              _nativeHevcLabel,
              RTCDataChannelInit()
                ..ordered = true
                ..maxRetransmits = 0,
            )
          : null;
      final offer = await _IceCandidates.gather(peer, await peer.createOffer(), tcpOnly: tcpOnly, lanAddress: lanAddresses?.local);
      return MediaClientSession._(
        renderer,
        input,
        peer: peer,
        clipboard: clipboard,
        offer: nativeHevc ? _HevcDescription.append(offer, null, directTcp: directTcpAddress != null) : offer,
        nativeVideo: nativeVideo,
        directTcpAddress: directTcpAddress,
        tcpOnly: tcpOnly,
        lanAddresses: lanAddresses,
        onClosed: onClosed,
      );
    } catch (error, stack) {
      await _MediaPeer.disposeAfterSetupError(peer, renderer?.dispose);
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// Creates a peer configured for direct connections.
  Future<RTCPeerConnection> _createPeer() async {
    await initialize();
    return createPeerConnection({'iceServers': <Object>[], 'sdpSemantics': 'unified-plan', 'bundlePolicy': 'max-bundle'});
  }

  /// Recognizes High Profile capabilities advertised by the receiver.
  static bool _h264HighProfile(RTCRtpCodecCapability codec) => _h264HighProfileId.hasMatch(codec.sdpFmtpLine ?? '');

  /// Prioritizes compatible codecs while preserving fallback formats.
  Future<void> _preferVideoCodecs(RTCRtpTransceiver transceiver) async {
    if (!_usesDesktopCapturer || transceiver.transceiverId.isEmpty) {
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
      Iterable<RTCRtpCodecCapability> matching(String name) => codecs.where((codec) => codec.mimeType.toLowerCase() == 'video/$name');
      final h264 = matching('h264');
      final preferred = <RTCRtpCodecCapability>{
        if (requested == 'h264-high') ...h264.where(_h264HighProfile),
        if (requested != 'h264' && requested != 'h264-high') ...matching(requested),
        ...h264,
      };
      if (preferred.isEmpty) return;
      await transceiver.setCodecPreferences([...preferred, ...codecs.where((codec) => !preferred.contains(codec))]);
    } catch (error) {
      debugPrint('Could not reorder video codecs ($error)');
    }
  }

  /// Resolves the capture identifier and rejects ambiguous screen selection.
  Future<String> _screenSourceId(String? sourceId) async {
    final screens = await desktopCapturer.getSources(types: [SourceType.Screen]);
    if (screens.isEmpty) {
      throw StateError('No screens available for capture');
    }
    if (sourceId == null && screens.length == 1) {
      return screens.single.id;
    }
    for (final screen in screens) {
      if (screen.id == sourceId) {
        return screen.id;
      }
    }
    throw StateError('Primary screen unavailable for capture');
  }

  /// Applies sender limits while preserving unrelated encoder settings.
  Future<void> _limitEncoding(RTCRtpSender sender, {required double scale, required int fps}) async {
    final parameters = sender.parameters;
    final encodings = parameters.encodings;
    if (encodings == null || encodings.isEmpty) {
      throw StateError('The encoder provided no stream settings');
    }
    const useMacBitrateFloor = bool.fromEnvironment('PUNK_MACOS_VIDEO_BITRATE_FLOOR', defaultValue: true);
    final minimumBitrate = useMacBitrateFloor && defaultTargetPlatform == TargetPlatform.macOS ? 10000000 : null;
    // The native plugin represents several unset parameters as zeros.
    // Omit unrelated settings to preserve the encoder defaults.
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
      throw StateError('The encoder rejected the stream settings');
    }
  }

  /// Fits video to the source and returns the effective profile.
  Future<StreamProfile> _fitEncoding(RTCRtpSender sender, ScreenCaptureSource source, StreamProfile profile) async {
    final scale = math.max(1.0, math.max(source.width / profile.width, source.height / profile.height));
    await _limitEncoding(sender, scale: scale, fps: profile.fps);
    return (width: (source.width / scale).floor(), height: (source.height / scale).floor(), fps: profile.fps);
  }
}

/// Request for a new encoding profile.
const _tuneProfile = 'stream-profile';

/// Response correlated with a profile request.
const _tuneAck = 'stream-profile-ack';

/// Control message for the host desktop dimensions.
const _desktopGeometry = 'stream-desktop';

/// Viewer request for capture statistics.
const _hostStatsRequest = 'host-stats';

/// Host response with current encoder measurements.
const _hostStatsReply = 'host-stats-reply';

/// Maximum character count for a statistics response.
const _hostStatsReplyLimit = 256;
