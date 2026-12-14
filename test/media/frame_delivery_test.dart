import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/media/frame_delivery.dart';

void main() {
  group('$FrameDelivery', () {
    var nowUs = 0;
    late FrameDelivery delivery;

    setUp(() {
      nowUs = 500000;
      delivery = FrameDelivery(() => nowUs);
    });

    test('Removes host statistics work and averages complete frames across different clock origins', () {
      delivery.synchronize(hostUs: 9999000, processingUs: 7000, elapsedUs: 9000);
      delivery.receive(9980000);
      nowUs += 16000;
      delivery.receive(10006000);
      expect(delivery.takeMeanMs(), 15);
      expect(delivery.takeMeanMs(), isNull);
    });

    test('Waits for a valid clock exchange and ignores future or stale timestamps', () {
      delivery.receive(123);
      delivery.synchronize(hostUs: 1000000, processingUs: 5000, elapsedUs: 3000);
      delivery.receive(999000);
      delivery.synchronize(hostUs: 1000000, processingUs: 0, elapsedUs: 30000);
      delivery.receive(999000);
      expect(delivery.takeMeanMs(), isNull);
      delivery.synchronize(hostUs: 1000000, processingUs: 0, elapsedUs: 2000);
      delivery.receive(1005000);
      nowUs += 7000000;
      delivery.receive(8000000);
      expect(delivery.takeMeanMs(), isNull);
    });

    test('Prefers the shortest exchange until it expires', () {
      delivery.synchronize(hostUs: 999000, processingUs: 0, elapsedUs: 2000);
      delivery.synchronize(hostUs: 996000, processingUs: 0, elapsedUs: 14000);
      delivery.receive(980000);
      expect(delivery.takeMeanMs(), 20);
      nowUs += 7000000;
      delivery.synchronize(hostUs: 7996000, processingUs: 0, elapsedUs: 14000);
      delivery.receive(7980000);
      expect(delivery.takeMeanMs(), 23);
    });
  });
}
