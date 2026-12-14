import 'package:stream_core/stream_core.dart';
import 'package:test/test.dart';

void main() {
  group('$StreamGeometry', () {
    test('Uses physical display pixels within the 4K area budget', () {
      expect(StreamGeometry.viewerProfile(width: 3440, height: 1440), (width: 3440, height: 1440, fps: 60));
      expect(StreamGeometry.viewerProfile(width: 5120, height: 1440, fps: 30), (width: 5120, height: 1440, fps: 30));
      expect(StreamGeometry.viewerProfile(width: 1080, height: 2560), (width: 1080, height: 2560, fps: 60));
      final oversize = StreamGeometry.viewerProfile(width: 5120, height: 2160);
      expect(oversize.width / oversize.height, closeTo(5120 / 2160, 0.003));
      expect(oversize.width * oversize.height, lessThanOrEqualTo(3840 * 2160));
      expect(StreamGeometry.viewerProfile(width: 0, height: 0), automaticStreamProfile);
    });

    test('Fits explicit video bounds only to the source display', () {
      const viewer = (width: 5120, height: 1440);
      const requested = (width: 1920, height: 1080, fps: 60);
      final bounds = StreamGeometry.viewerEncoding(requested, viewer);
      expect(bounds, requested);
      expect(StreamGeometry.forDesktop(bounds!, (width: 2560, height: 1440)), requested);
      expect(StreamGeometry.viewerEncoding(automaticStreamProfile, (width: 1920, height: 1080)), automaticStreamProfile);
    });

    test('Uses the viewer display for automatic video bounds', () {
      expect(StreamGeometry.viewerEncoding(null, (width: 5120, height: 1440)), (width: 5120, height: 1440, fps: 60));
      expect(StreamGeometry.viewerEncoding(null, null), isNull);
    });

    test('Keeps video quality independent of desktop size', () {
      expect(StreamGeometry.forDesktop(automaticStreamQuality, (width: 3840, height: 2160)), automaticStreamQuality);
      final encoding = StreamGeometry.forDesktop((width: 1280, height: 720, fps: 15), (width: 3840, height: 1080));
      expect(encoding.width / encoding.height, closeTo(32 / 9, 0.02));
      expect(encoding.width, 1280);
      expect(encoding.height, 360);
      expect(encoding.fps, 15);
    });
  });
}
