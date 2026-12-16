import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Controls the host encoder and its compressed video events.
final class NativeHevcCapture {
  const NativeHevcCapture._(this._channel, this._hevcEvents, this.encoder);

  /// Native implementation for the current host.
  static NativeHevcCapture? get current => switch (defaultTargetPlatform) {
    TargetPlatform.macOS => const NativeHevcCapture._(
      MethodChannel('punk_stream_hopper/macos'),
      EventChannel('punk_macos/native_hevc_frames'),
      'VideoToolbox HEVC',
    ),
    TargetPlatform.linux => const NativeHevcCapture._(
      MethodChannel('punk_stream_hopper/linux/hevc_capture'),
      EventChannel('punk_stream_hopper/linux/hevc_frames'),
      'FFmpeg HEVC',
    ),
    TargetPlatform.windows => const NativeHevcCapture._(
      MethodChannel('punk_stream_hopper/windows/hevc_capture'),
      EventChannel('punk_stream_hopper/windows/hevc_frames'),
      'Media Foundation HEVC',
    ),
    _ => null,
  };

  /// Host system commands.
  final MethodChannel _channel;

  /// Encoded video events from the host.
  final EventChannel _hevcEvents;

  /// Encoder family for the statistics overlay.
  final String encoder;

  /// Checks whether an optional platform encoder is available.
  Future<bool> isAvailable() async {
    try {
      return await _channel.invokeMethod<bool>('supportsNativeHevcCapture') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Samples the host uptime clock used by native video timestamps in microseconds.
  Future<int?> nativeHevcClockUs() => _channel.invokeMethod<int>('nativeHevcClockUs');

  /// Encoded access units with presentation times in microseconds.
  Stream<({Uint8List data, int timestampUs, bool keyFrame})> get nativeHevcFrames => _hevcEvents.receiveBroadcastStream().map(
    (event) => switch (event) {
      {'data': final Uint8List data, 'timestampUs': final int timestampUs, 'keyFrame': final bool keyFrame} => (
        data: data,
        timestampUs: timestampUs,
        keyFrame: keyFrame,
      ),
      _ => throw const FormatException('Invalid native HEVC frame'),
    },
  );

  /// Starts HEVC encoding for the selected display.
  Future<void> startNativeHevcCapture({
    required String sourceId,
    required int width,
    required int height,
    required int fps,
    required int bitrate,
  }) => _channel.invokeMethod<void>('startNativeHevcCapture', {
    'sourceId': sourceId,
    'width': width,
    'height': height,
    'fps': fps,
    'bitrate': bitrate,
  });

  /// Requests a new independently decodable frame.
  Future<void> requestNativeHevcKeyframe() => _channel.invokeMethod<void>('requestNativeHevcKeyframe');

  /// Stops native encoding and capture.
  Future<void> stopNativeHevcCapture() => _channel.invokeMethod<void>('stopNativeHevcCapture');
}

/// Decodes complete HEVC access units into a Flutter texture.
final class NativeHevcDecoder {
  const NativeHevcDecoder._(this._channel, this.decoder);

  /// Native implementation for the current viewer.
  static NativeHevcDecoder? get current => switch (defaultTargetPlatform) {
    TargetPlatform.windows => const NativeHevcDecoder._(MethodChannel('punk_stream_hopper/windows'), 'D3D11VA'),
    TargetPlatform.macOS => const NativeHevcDecoder._(MethodChannel('punk_stream_hopper/macos/hevc_decoder'), 'VideoToolbox'),
    TargetPlatform.linux => const NativeHevcDecoder._(MethodChannel('punk_stream_hopper/linux/hevc_decoder'), 'FFmpeg HEVC'),
    _ => null,
  };

  /// Viewer texture and decoder commands.
  final MethodChannel _channel;

  /// Decoder family for the statistics overlay.
  final String decoder;

  /// Whether a new keyframe can restore decoder state after this platform error.
  static bool canRecover(String code) => const {
    'windows_native_hevc_busy',
    'windows_native_hevc_keyframe',
    'linux_native_hevc_keyframe',
    'macos_native_hevc_keyframe',
  }.contains(code);

  /// Checks allocation for a proposed stream before sending an offer.
  Future<bool> supports({required int width, required int height, required int fps}) async {
    try {
      final texture = await createNativeHevcDecoder(width: width, height: height, fps: fps);
      await closeNativeHevcDecoder(texture);
      return true;
    } on StateError {
      return false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Allocates a decoder and returns its Flutter texture identifier.
  Future<int> createNativeHevcDecoder({required int width, required int height, required int fps, bool nativeSurface = false}) async {
    final textureId = await _channel.invokeMethod<int>('createNativeHevcDecoder', {
      'width': width,
      'height': height,
      'fps': fps,
      if (nativeSurface) 'nativeSurface': true,
    });
    if (textureId == null || textureId < 0) {
      throw StateError('Could not create an HEVC decoder texture');
    }
    return textureId;
  }

  /// Submits a compressed access unit to the native decoder.
  Future<bool> pushNativeHevcFrame({
    required int textureId,
    required Uint8List data,
    required int timestampUs,
    required bool keyFrame,
    int? traceSequence,
  }) async =>
      await _channel.invokeMethod<bool>('pushNativeHevcFrame', {
        'textureId': textureId,
        'data': data,
        'timestampUs': timestampUs,
        'keyFrame': keyFrame,
        'traceSequence': ?traceSequence,
      }) ??
      false;

  /// Collects decoder timing events since the previous sample.
  Future<Int64List?> takeNativeHevcTrace(int textureId) =>
      _channel.invokeMethod<Int64List>('takeNativeHevcTrace', {'textureId': textureId});

  /// Releases the decoder and its shared texture.
  Future<void> closeNativeHevcDecoder(int textureId) => _channel.invokeMethod<void>('closeNativeHevcDecoder', {'textureId': textureId});
}
