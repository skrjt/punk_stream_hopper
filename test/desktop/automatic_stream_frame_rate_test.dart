import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/desktop/stream_diagnostics.dart';

StreamDiagnostics _sample({
  double available = 2.6,
  double captureFps = 60,
  double roundTripMs = 160,
  String reason = 'bandwidth',
}) => (
  width: 1600,
  height: 900,
  fps: 55,
  bitrateMbps: 2.6,
  jitterMs: 10,
  jitterBufferMs: 25,
  droppedFrames: 0,
  averageDecodeMs: null,
  decoderImplementation: null,
  keyFramesDecoded: null,
  freezeCount: null,
  codec: 'H.264',
  packetLossPercent: 0,
  roundTripMs: roundTripMs,
  stalled: false,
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

void main() {
  test('Снижает FPS после устойчивого ограничения и возвращает при запасе', () {
    final policy = AutomaticStreamFrameRate();
    expect(policy.observe(_sample()), isFalse);
    expect(policy.limit, isNull);
    expect(policy.observe(_sample()), isTrue);
    expect(policy.limit, 30);

    for (var count = 0; count < 4; count++) {
      expect(policy.observe(_sample(available: 8, roundTripMs: 20)), isFalse);
    }
    expect(policy.observe(_sample(available: 8, roundTripMs: 20)), isTrue);
    expect(policy.limit, isNull);
  });

  test('Неподвижный кадр и одиночный скачок сохраняют исходный предел', () {
    final policy = AutomaticStreamFrameRate();
    expect(policy.observe(_sample()), isFalse);
    expect(policy.observe(_sample(captureFps: 5)), isFalse);
    expect(policy.observe(_sample()), isFalse);
    expect(policy.limit, isNull);
  });
}
