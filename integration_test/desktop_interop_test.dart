import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:punk_stream_hopper/desktop/lan_desktop_platform.dart';
import 'package:punk_stream_hopper/desktop/linux_remote_desktop_platform.dart';
import 'package:punk_stream_hopper/desktop/macos_remote_desktop_platform.dart';
import 'package:punk_stream_hopper/desktop/windows_remote_desktop_platform.dart';
import 'package:punk_stream_hopper/platform/linux_desktop_controls.dart';
import 'package:punk_stream_hopper/platform/macos_desktop_controls.dart';
import 'package:punk_stream_hopper/platform/windows_desktop_controls.dart';
import 'package:stream_core/stream_core.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final role = Platform.environment['PSH_TEST_ROLE'];
  final path = Platform.environment['PSH_TEST_INVITATION'];
  group('$LanDesktopPlatform', () {
    testWidgets(
      'Exchanges a live desktop frame across two computers',
      (tester) async {
        if (!StreamGeometry.isValidProfile(_Interop.profile)) fail('Unsupported PSH test dimensions or frame rate.');
        if (_Interop.motionSeconds < 0 || _Interop.motionSeconds > 60) fail('PSH_TEST_MOTION_SECONDS must be between 0 and 60.');
        AnimationController? motion;
        if (_Interop.motionSeconds > 0) {
          final previous = binding.framePolicy;
          binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
          addTearDown(() => binding.framePolicy = previous);
          if (role == 'host') {
            motion = AnimationController(vsync: tester, duration: const Duration(seconds: 2))..repeat(reverse: true);
          }
        }
        final platform = switch (Platform.operatingSystem) {
          'linux' => LinuxRemoteDesktopPlatform(controls: const LinuxDesktopControls(), discovery: null),
          'macos' => MacOsRemoteDesktopPlatform(controls: const MacOsDesktopControls(), discovery: null),
          'windows' => WindowsRemoteDesktopPlatform(controls: const WindowsDesktopControls(), discovery: null),
          _ => throw UnsupportedError('A desktop target is required'),
        };
        final file = File(path!);
        try {
          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: motion == null
                  ? const Center(child: Text('PSH desktop interoperability test'))
                  : CustomPaint(
                      painter: _MotionPattern(motion),
                      child: Center(
                        child: Text(
                          'PSH   ${_Interop.profile.width} × ${_Interop.profile.height}   Target ${_Interop.profile.fps} fps',
                          style: const TextStyle(fontSize: 24, color: Color(0xFFFFFFFF)),
                        ),
                      ),
                    ),
            ),
          );
          await tester.pump();
          if (role == 'host') {
            await tester.runAsync(() => _Interop.host(platform, file));
          } else {
            await _Interop.view(tester, platform, file);
          }
        } finally {
          motion?.dispose();
          await tester.runAsync(platform.close);
        }
      },
      skip: !const {'host', 'viewer'}.contains(role) || path == null || path.isEmpty,
      timeout: const Timeout(Duration(minutes: 3)),
    );
  });
}

abstract final class _Interop {
  static final motionSeconds = int.parse(Platform.environment['PSH_TEST_MOTION_SECONDS'] ?? '0');
  static final StreamProfile profile = (
    width: int.parse(Platform.environment['PSH_TEST_WIDTH'] ?? '1280'),
    height: int.parse(Platform.environment['PSH_TEST_HEIGHT'] ?? '720'),
    fps: int.parse(Platform.environment['PSH_TEST_FPS'] ?? '30'),
  );
  static const _pollInterval = Duration(milliseconds: 250);

  static Future<void> host(LanDesktopPlatform platform, File file) async {
    final done = File('${file.path}.done');
    final temporary = File('${file.path}.$pid.tmp');
    if (await done.exists() || await file.exists()) {
      fail('Use a fresh invitation path for each run.');
    }
    final host = await platform.startHosting(profile);
    final invitation = host.invitation;
    try {
      await file.parent.create(recursive: true);
      await temporary.create(exclusive: true);
      await temporary.writeAsString(invitation.code, flush: true);
      await temporary.rename(file.path);
      final elapsed = Stopwatch()..start();
      // The host issues a new invitation after the peer disconnects.
      while (identical(host.invitation, invitation) && !await done.exists()) {
        if (elapsed.elapsed >= const Duration(seconds: 170)) fail('Timed out waiting for the viewer to finish.');
        await Future<void>.delayed(_pollInterval);
      }
    } finally {
      await host.close();
      if (await temporary.exists()) await temporary.delete();
      if (await file.exists() && await file.readAsString() == invitation.code) await file.delete();
    }
  }

  static Future<void> view(WidgetTester tester, LanDesktopPlatform platform, File file) async {
    var disconnected = false;
    final client = await tester.runAsync(() async {
      final elapsed = Stopwatch()..start();
      while (!await file.exists()) {
        if (elapsed.elapsed >= const Duration(minutes: 2)) fail('Timed out waiting for an invitation.');
        await Future<void>.delayed(_pollInterval);
      }
      final invitation = PairingInvitation.parse(await file.readAsString());
      final display = tester.view.display.size;
      return platform.connect(
        invitation,
        profile: profile,
        desktopSize: StreamGeometry.viewerDesktop(width: display.width, height: display.height),
        displayMode: StreamDisplayMode.existing,
        onClosed: () => disconnected = true,
      );
    });
    if (client == null) fail('No viewer session was established.');
    try {
      client.setClipboardSyncEnabled(false);
      await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: client.buildSurface()));
      await tester.pump();
      expect(client.aspectRatioChanges.value, greaterThan(0));
      expect(find.byType(Texture), findsOneWidget);
      if (motionSeconds > 0) {
        await tester.runAsync(() => Future<void>.delayed(Duration(seconds: motionSeconds)));
        final sample = client.streamDiagnostics.value;
        expect(sample, isNotNull, reason: 'No stream diagnostics were received.');
        if (profile.fps > 60) expect(sample?.codec, 'HEVC Native', reason: 'The connection fell back to standard WebRTC.');
        expect(disconnected, isFalse, reason: 'The session ended before the measurement interval finished.');
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(client.close);
    }
  }
}

/// Moves two striped blocks across a fixed grid without rebuilding the widget tree.
final class _MotionPattern extends CustomPainter {
  _MotionPattern(this.position) : super(repaint: position);

  final Animation<double> position;
  final _grid = Paint()..color = const Color(0xFF65788C);
  final _stripe = Paint();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawColor(const Color(0xFF0D1925), BlendMode.src);
    for (var x = 0.0; x < size.width; x += 32) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), _grid);
    }
    for (var y = 0.0; y < size.height; y += 32) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), _grid);
    }
    final width = size.width / 4;
    final travel = size.width - width;
    for (var i = 0; i < 16; i++) {
      final offset = i * width / 16;
      _stripe.color = i.isEven ? const Color(0xFF44E8CC) : const Color(0xFF0B3857);
      canvas.drawRect(Rect.fromLTWH(position.value * travel + offset, size.height * .1, width / 16, size.height * .25), _stripe);
      _stripe.color = i.isEven ? const Color(0xFFFFC85F) : const Color(0xFF651C43);
      canvas.drawRect(Rect.fromLTWH((1 - position.value) * travel + offset, size.height * .65, width / 16, size.height * .25), _stripe);
    }
  }

  @override
  bool shouldRepaint(_MotionPattern oldDelegate) => position != oldDelegate.position;
}
