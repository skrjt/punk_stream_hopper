import 'package:material_ui/material_ui.dart';
import 'package:stream_core/stream_core.dart';

enum _Resolution {
  auto('Авто', 3840, 2160),
  hd('1080p', 1920, 1080),
  qhd('1440p', 2560, 1440),
  uhd('4K', 3840, 2160);

  const _Resolution(this.label, this.width, this.height);

  final String label;
  final int width;
  final int height;
}

enum _FrameRate {
  auto('Авто', 60),
  fps30('30 FPS', 30),
  fps60('60 FPS', 60);

  const _FrameRate(this.label, this.fps);

  final String label;
  final int fps;
}

/// Настройки качества, которые зритель запрашивает у хоста.
class StreamProfileFields extends StatefulWidget {
  const StreamProfileFields({
    this.initialProfile,
    this.enabled = true,
    required this.onChanged,
    super.key,
  });

  final StreamProfile? initialProfile;
  final bool enabled;
  final ValueChanged<StreamProfile?> onChanged;

  @override
  State<StreamProfileFields> createState() => _StreamProfileFieldsState();
}

class _StreamProfileFieldsState extends State<StreamProfileFields> {
  late _Resolution _resolution = _Resolution.values
      .skip(1)
      .firstWhere(
        (resolution) =>
            resolution.width == widget.initialProfile?.width &&
            resolution.height == widget.initialProfile?.height,
        orElse: () => _Resolution.auto,
      );
  late _FrameRate _frameRate = _FrameRate.values
      .skip(1)
      .firstWhere(
        (rate) => rate.fps == widget.initialProfile?.fps,
        orElse: () => _FrameRate.auto,
      );

  StreamProfile? get _profile {
    if (_resolution == _Resolution.auto) {
      if (_frameRate == _FrameRate.auto) return null;
      final size = View.of(context).display.size;
      return viewerStreamProfile(
        width: size.width,
        height: size.height,
        fps: _frameRate.fps,
      );
    }
    return (
      width: _resolution.width,
      height: _resolution.height,
      fps: _frameRate.fps,
    );
  }

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: DropdownButtonFormField<_Resolution>(
          initialValue: _resolution,
          decoration: const InputDecoration(labelText: 'Разрешение'),
          isExpanded: true,
          items: [
            for (final resolution in _Resolution.values)
              DropdownMenuItem(
                value: resolution,
                child: Text(resolution.label),
              ),
          ],
          onChanged: widget.enabled ? _selectResolution : null,
        ),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: DropdownButtonFormField<_FrameRate>(
          initialValue: _frameRate,
          decoration: const InputDecoration(labelText: 'Частота кадров'),
          isExpanded: true,
          items: [
            for (final rate in _FrameRate.values)
              DropdownMenuItem(value: rate, child: Text(rate.label)),
          ],
          onChanged: widget.enabled ? _selectFrameRate : null,
        ),
      ),
    ],
  );

  void _selectResolution(_Resolution? resolution) {
    if (resolution == null) return;
    setState(() => _resolution = resolution);
    widget.onChanged(_profile);
  }

  void _selectFrameRate(_FrameRate? rate) {
    if (rate == null) return;
    setState(() => _frameRate = rate);
    widget.onChanged(_profile);
  }
}
