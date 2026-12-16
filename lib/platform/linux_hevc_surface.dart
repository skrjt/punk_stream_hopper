import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Aligns video drawn by GTK with the Flutter input surface on Wayland.
class LinuxHevcSurface extends StatefulWidget {
  const LinuxHevcSurface({required this.textureId, super.key});

  /// Decoder whose frames are displayed in this region.
  final int textureId;

  @override
  State<LinuxHevcSurface> createState() => _LinuxHevcSurfaceState();
}

class _LinuxHevcSurfaceState extends State<LinuxHevcSurface> {
  static const _channel = MethodChannel('punk_stream_hopper/linux/hevc_decoder');
  bool _useTexture = false;
  Rect? _viewport;

  Future<void> _update(Duration _) async {
    if (!mounted || _useTexture) return;
    final box = context.findRenderObject() as RenderBox;
    final scale = View.of(context).devicePixelRatio;
    final rect = box.localToGlobal(Offset.zero) * scale & (box.size * scale);
    if (rect == _viewport) return;
    _viewport = rect;
    try {
      final enabled = await _channel.invokeMethod<bool>('setNativeHevcViewport', {
        'textureId': widget.textureId,
        'x': rect.left.round(),
        'y': rect.top.round(),
        'width': rect.right.round() - rect.left.round(),
        'height': rect.bottom.round() - rect.top.round(),
      });
      if (enabled == true) return;
    } on MissingPluginException {
      // Older runners and X11 viewers use Flutter's texture compositor.
    }
    if (mounted) setState(() => _useTexture = true);
  }

  @override
  Widget build(BuildContext context) {
    if (_useTexture) return Texture(textureId: widget.textureId);
    return LayoutBuilder(
      builder: (context, constraints) {
        WidgetsBinding.instance.addPostFrameCallback(_update);
        return const CustomPaint(painter: _VideoViewport(), child: SizedBox.expand());
      },
    );
  }
}

/// Leaves the video area transparent while preserving overlaid controls.
class _VideoViewport extends CustomPainter {
  const _VideoViewport();

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRect(Offset.zero & size, Paint()..blendMode = BlendMode.clear);

  @override
  bool shouldRepaint(_VideoViewport oldDelegate) => false;
}
