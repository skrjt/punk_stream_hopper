import 'package:stream_core/stream_core.dart';
import 'package:test/test.dart';

void main() {
  group('$AutomaticStreamFrameRate', () {
    group('$StreamHealth', () {
      test('Requires both traffic measurements and playback for an excellent rating', () {
        expect(StreamHealth.assess(_Diagnostics.sample(roundTripMs: null, reason: 'none')), StreamHealth.insufficient);
        expect(StreamHealth.assess(_Diagnostics.sample(roundTripMs: 2, reason: 'none', fps: 0)), StreamHealth.insufficient);
        expect(StreamHealth.assess(_Diagnostics.sample(roundTripMs: 2, reason: 'none', fps: 1)), StreamHealth.healthy);
      });

      test('Applies latency thresholds inclusively', () {
        expect(StreamHealth.assess(_Diagnostics.sample(roundTripMs: 69, reason: 'none')), StreamHealth.healthy);
        expect(StreamHealth.assess(_Diagnostics.sample(roundTripMs: 70)), StreamHealth.elevatedLatency);
        expect(StreamHealth.assess(_Diagnostics.sample(roundTripMs: 150)), StreamHealth.highLatency);
      });

      test('Rates slow video independently of the control channel', () {
        expect(StreamHealth.assess(_Diagnostics.sample(roundTripMs: 3, delivery: 50)), StreamHealth.videoDelay);
        expect(StreamHealth.assess(_Diagnostics.sample(roundTripMs: 3, delivery: 100)), StreamHealth.severeVideoDelay);
      });

      test('Prioritizes a stall over loss, jitter and host limitations', () {
        expect(StreamHealth.assess(_Diagnostics.sample(stalled: true, loss: 3)), StreamHealth.stalled);
        expect(StreamHealth.assess(_Diagnostics.sample(loss: 2)), StreamHealth.severeLoss);
        expect(StreamHealth.assess(_Diagnostics.sample(roundTripMs: 3, loss: 1)), StreamHealth.packetLoss);
        expect(StreamHealth.assess(_Diagnostics.sample(roundTripMs: 3)), StreamHealth.bandwidthLimited);
      });
    });

    test('Lowers FPS after sustained congestion and restores it with headroom', () {
      final policy = AutomaticStreamFrameRate();
      expect(policy.observe(_Diagnostics.sample()), isFalse);
      expect(policy.limit, isNull);
      expect(policy.observe(_Diagnostics.sample()), isTrue);
      expect(policy.limit, 30);

      for (var count = 0; count < 4; count++) {
        expect(policy.observe(_Diagnostics.sample(available: 8, roundTripMs: 20)), isFalse);
      }
      expect(policy.observe(_Diagnostics.sample(available: 8, roundTripMs: 20)), isTrue);
      expect(policy.limit, isNull);
    });

    test('Ignores static content and a single spike', () {
      final policy = AutomaticStreamFrameRate();
      expect(policy.observe(_Diagnostics.sample()), isFalse);
      expect(policy.observe(_Diagnostics.sample(captureFps: 5)), isFalse);
      expect(policy.observe(_Diagnostics.sample()), isFalse);
      expect(policy.limit, isNull);
    });
  });
}

abstract final class _Diagnostics {
  static StreamDiagnostics sample({
    double available = 2.6,
    double captureFps = 60,
    double? roundTripMs = 160,
    double fps = 55,
    double? delivery,
    double loss = 0,
    bool stalled = false,
    String reason = 'bandwidth',
  }) => (
    width: 1600,
    height: 900,
    fps: fps,
    bitrateMbps: 2.6,
    jitterMs: 10,
    jitterBufferMs: 25,
    droppedFrames: 0,
    averageDecodeMs: null,
    decoderImplementation: null,
    keyFramesDecoded: null,
    freezeCount: null,
    codec: 'H.264',
    packetLossPercent: loss,
    frameDeliveryMs: delivery,
    receiverProcessingMs: null,
    roundTripMs: roundTripMs,
    stalled: stalled,
    candidateProtocol: 'UDP',
    host: (
      captureFps: captureFps,
      encodedFps: 55,
      averageEncodeMs: null,
      availableOutgoingMbps: available,
      qualityLimitationReason: reason,
      encoderImplementation: null,
      powerEfficientEncoder: null,
    ),
  );
}
