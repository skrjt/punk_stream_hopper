import 'package:stream_core/stream_core.dart';
import 'package:test/test.dart';

void main() {
  test('Авто использует физические пиксели экрана в пределах площади 4K', () {
    expect(viewerStreamProfile(width: 3440, height: 1440), (
      width: 3440,
      height: 1440,
      fps: 60,
    ));
    expect(viewerStreamProfile(width: 5120, height: 1440, fps: 30), (
      width: 5120,
      height: 1440,
      fps: 30,
    ));
    expect(viewerStreamProfile(width: 1080, height: 2560), (
      width: 1080,
      height: 2560,
      fps: 60,
    ));
    final oversize = viewerStreamProfile(width: 5120, height: 2160);
    expect(oversize.width / oversize.height, closeTo(5120 / 2160, 0.003));
    expect(oversize.width * oversize.height, lessThanOrEqualTo(3840 * 2160));
    expect(viewerStreamProfile(width: 0, height: 0), automaticStreamProfile);
  });

  test('Качество видео не привязано к размеру рабочего стола', () {
    expect(
      encodingProfileForDesktop(automaticStreamQuality, (
        width: 3840,
        height: 2160,
      )),
      automaticStreamQuality,
    );
    final encoding = encodingProfileForDesktop(
      (width: 1280, height: 720, fps: 15),
      (width: 3840, height: 1080),
    );
    expect(encoding.width / encoding.height, closeTo(32 / 9, 0.02));
    expect(encoding.width, 1280);
    expect(encoding.height, 360);
    expect(encoding.fps, 15);
  });
}
