import 'package:stream_core/stream_core.dart';
import 'package:test/test.dart';

void main() {
  test('Авто использует разрешение экрана зрителя в пределах 4K', () {
    expect(viewerStreamProfile(width: 3440, height: 1440), (
      width: 3440,
      height: 1440,
      fps: 60,
    ));
    expect(viewerStreamProfile(width: 5120, height: 2160, fps: 30), (
      width: 3840,
      height: 1620,
      fps: 30,
    ));
    expect(viewerStreamProfile(width: 1080, height: 2560), (
      width: 910,
      height: 2160,
      fps: 60,
    ));
    expect(viewerStreamProfile(width: 0, height: 0), automaticStreamProfile);
  });
}
