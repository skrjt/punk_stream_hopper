import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';

/// Never infer an operating system from an advertised computer name.
String? platformLabel(String? platform) => switch (platform) {
  'macos' => 'macOS',
  'windows' => 'Windows',
  'linux' => 'Linux',
  'android' => 'Android',
  'ios' => 'iOS',
  _ => null,
};

/// Platform badge shared by the device list and access prompts.
class DevicePlatformIcon extends StatelessWidget {
  const DevicePlatformIcon(this.platform, {super.key});

  final String? platform;

  @override
  Widget build(BuildContext context) {
    final (color, icon) = switch (platform) {
      'macos' || 'ios' => (const Color(0xFFE5D9FA), Icons.apple),
      'windows' => (const Color(0xFF72C9FF), Icons.window_rounded),
      'linux' => (const Color(0xFFFFC85C), null),
      'android' => (const Color(0xFF63DEAC), Icons.android_rounded),
      _ => (Theme.of(context).colorScheme.onSurfaceVariant, Icons.devices_other_rounded),
    };
    return Tooltip(
      message: platformLabel(platform) ?? context.strings.unknownPlatform,
      child: Container(
        width: 40,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: color.withValues(alpha: 0.11), borderRadius: BorderRadius.circular(13)),
        child: icon == null ? const CustomPaint(size: Size.square(26), painter: _PenguinPainter()) : Icon(icon, size: 23, color: color),
      ),
    );
  }
}

/// Small Linux penguin drawn without relying on installed emoji fonts.
class _PenguinPainter extends CustomPainter {
  const _PenguinPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final dark = Paint()..color = const Color(0xFF181623);
    final light = Paint()..color = const Color(0xFFFFF6E4);
    final gold = Paint()..color = const Color(0xFFFFC85C);
    void oval(Paint paint, double x, double y, double w, double h) =>
        canvas.drawOval(Rect.fromCenter(center: Offset(x, y), width: w, height: h), paint);
    oval(dark, 13, 9, 14, 17);
    oval(dark, 13, 16, 21, 17);
    oval(light, 13, 16.5, 14, 14);
    for (final side in [-1.0, 1.0]) {
      oval(light, 13 + side * 2.4, 8, 4.3, 5.8);
      oval(dark, 13 + side * 2, 8.5, 2, 3);
      oval(gold, 13 + side * 6.7, 22.4, 8.5, 5);
    }
    oval(gold, 13, 11, 8, 4.5);
  }

  @override
  bool shouldRepaint(_PenguinPainter oldDelegate) => false;
}
