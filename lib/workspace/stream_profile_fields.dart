import 'package:material_ui/material_ui.dart';
import 'package:stream_core/stream_core.dart';

enum _Resolution {
  automatic(null),
  hd('1080p', (width: 1920, height: 1080)),
  qhd('1440p', (width: 2560, height: 1440)),
  uhd('4K', (width: 3840, height: 2160)),
  ultrawideLarge('5120 × 1440', (width: 5120, height: 1440)),
  ultrawide4096('4096 × 1152', (width: 4096, height: 1152)),
  ultrawideMedium('3840 × 1080', (width: 3840, height: 1080)),
  ultrawideSmall('2560 × 720', (width: 2560, height: 720)),
  custom('Своё разрешение');

  const _Resolution(this.label, [this.size]);

  final String? label;
  final StreamDesktopSize? size;

  static _Resolution forSize(StreamDesktopSize? size) {
    if (size == null) return automatic;
    return values.firstWhere(
      (resolution) => resolution.size == size,
      orElse: () => custom,
    );
  }
}

enum _FrameRate {
  automatic('Авто', null),
  monitor('По частоте монитора', null),
  fps30('30 FPS', 30),
  fps60('60 FPS', 60),
  fps90('90 FPS', 90),
  fps120('120 FPS', 120);

  const _FrameRate(this.label, this.fps);

  final String label;
  final int? fps;
}

typedef _ResolutionSelection = ({StreamDesktopSize? size, bool isValid});

class StreamProfileSelection {
  const StreamProfileSelection({this.size, this.fps, this.isValid = true});

  final StreamDesktopSize? size;
  final int? fps;
  final bool isValid;

  StreamProfile? resolve(StreamDesktopSize? desktop) {
    if (size == null && fps == null) return null;
    final rate = fps ?? automaticStreamProfile.fps;
    final resolution = size;
    if (resolution == null) {
      return viewerStreamProfile(
        width: (desktop?.width ?? automaticStreamProfile.width).toDouble(),
        height: (desktop?.height ?? automaticStreamProfile.height).toDouble(),
        fps: rate,
      );
    }
    return (width: resolution.width, height: resolution.height, fps: rate);
  }
}

class StreamDesktopSizeFields extends StatelessWidget {
  const StreamDesktopSizeFields({
    required this.viewerSize,
    required this.enabled,
    required this.onChanged,
    super.key,
  });

  final StreamDesktopSize viewerSize;
  final bool enabled;
  final void Function(StreamDesktopSize? size, bool isValid) onChanged;

  @override
  Widget build(BuildContext context) => _ResolutionFields(
    fieldName: 'desktop',
    dropdownKey: const ValueKey('connectionDesktopResolution'),
    label: 'Разрешение рабочего стола',
    automaticLabel: 'Как на этом мониторе',
    customSize: viewerSize,
    enabled: enabled,
    validate: isValidStreamDesktopSize,
    invalidMessage:
        'Введите чётные размеры от 320 × 240. Максимум 7680 по каждой '
        'стороне и не более 8 294 400 пикселей.',
    onChanged: (selection) => onChanged(selection.size, selection.isValid),
  );
}

/// Настройки качества, которые зритель запрашивает у хоста.
class StreamProfileFields extends StatefulWidget {
  const StreamProfileFields({
    this.initialProfile,
    this.desktopSize,
    this.enabled = true,
    this.allowHighFrameRate = false,
    this.monitorFps,
    required this.onChanged,
    super.key,
  });

  final StreamProfile? initialProfile;
  final StreamDesktopSize? desktopSize;
  final bool enabled;
  final bool allowHighFrameRate;
  final int? monitorFps;
  final ValueChanged<StreamProfileSelection> onChanged;

  @override
  State<StreamProfileFields> createState() => _StreamProfileFieldsState();
}

class _StreamProfileFieldsState extends State<StreamProfileFields> {
  late final StreamDesktopSize? _initialSize = switch (widget.initialProfile) {
    (width: final width, height: final height, fps: _) => (
      width: width,
      height: height,
    ),
    null => null,
  };
  late _ResolutionSelection _resolution = (size: _initialSize, isValid: true);
  late _FrameRate _frameRate = _FrameRate.values.firstWhere(
    (rate) => rate.fps == widget.initialProfile?.fps,
    orElse: () => _FrameRate.automatic,
  );

  @override
  Widget build(BuildContext context) => _ResolutionFields(
    fieldName: 'video',
    dropdownKey: const ValueKey('streamVideoResolution'),
    label: 'Разрешение',
    automaticLabel: 'Как рабочий стол',
    initialSize: _initialSize,
    customSize:
        widget.desktopSize ??
        (
          width: automaticStreamQuality.width,
          height: automaticStreamQuality.height,
        ),
    enabled: widget.enabled,
    validate: (size) => isValidStreamProfile((
      width: size.width,
      height: size.height,
      fps: automaticStreamProfile.fps,
    )),
    invalidMessage:
        'Введите положительные чётные размеры. Максимум 7680 по каждой '
        'стороне и не более 8 294 400 пикселей.',
    onChanged: (selection) {
      _resolution = selection;
      _notify();
    },
    trailing: DropdownButtonFormField<_FrameRate>(
      key: const ValueKey('streamVideoFrameRate'),
      initialValue: _frameRate,
      decoration: const InputDecoration(labelText: 'Частота кадров'),
      isExpanded: true,
      items: [
        for (final rate in _FrameRate.values)
          if (rate == _frameRate ||
              (rate == _FrameRate.monitor
                  ? widget.monitorFps != null
                  : widget.allowHighFrameRate || (rate.fps ?? 0) <= 60))
            DropdownMenuItem(
              value: rate,
              child: Text(
                rate == _FrameRate.monitor && widget.monitorFps != null
                    ? '${rate.label} (${widget.monitorFps} FPS)'
                    : rate.label,
              ),
            ),
      ],
      onChanged: widget.enabled
          ? (rate) {
              if (rate == null) return;
              setState(() => _frameRate = rate);
              _notify();
            }
          : null,
    ),
  );

  void _notify() => widget.onChanged(
    StreamProfileSelection(
      size: _resolution.size,
      fps: _frameRate == _FrameRate.monitor
          ? widget.monitorFps
          : _frameRate.fps,
      isValid: _resolution.isValid,
    ),
  );
}

class _ResolutionFields extends StatefulWidget {
  const _ResolutionFields({
    required this.fieldName,
    required this.dropdownKey,
    required this.label,
    required this.automaticLabel,
    required this.customSize,
    required this.enabled,
    required this.validate,
    required this.invalidMessage,
    required this.onChanged,
    this.initialSize,
    this.trailing,
  });

  final String fieldName;
  final Key dropdownKey;
  final String label;
  final String automaticLabel;
  final StreamDesktopSize? initialSize;
  final StreamDesktopSize customSize;
  final bool enabled;
  final bool Function(StreamDesktopSize) validate;
  final String invalidMessage;
  final ValueChanged<_ResolutionSelection> onChanged;
  final Widget? trailing;

  @override
  State<_ResolutionFields> createState() => _ResolutionFieldsState();
}

class _ResolutionFieldsState extends State<_ResolutionFields> {
  late _Resolution _mode = _Resolution.forSize(widget.initialSize);
  late String _width = (widget.initialSize ?? widget.customSize).width
      .toString();
  late String _height = (widget.initialSize ?? widget.customSize).height
      .toString();

  _ResolutionSelection get _selection {
    if (_mode != _Resolution.custom) return (size: _mode.size, isValid: true);
    final width = int.tryParse(_width, radix: 10);
    final height = int.tryParse(_height, radix: 10);
    if (width == null || height == null) return (size: null, isValid: false);
    final size = (width: width, height: height);
    return (size: size, isValid: widget.validate(size));
  }

  @override
  Widget build(BuildContext context) {
    final resolution = DropdownButtonFormField<_Resolution>(
      key: widget.dropdownKey,
      initialValue: _mode,
      decoration: InputDecoration(labelText: widget.label),
      isExpanded: true,
      items: [
        for (final option in _Resolution.values)
          DropdownMenuItem(
            value: option,
            child: Text(
              option.label ?? widget.automaticLabel,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: widget.enabled
          ? (option) {
              if (option == null) return;
              setState(() => _mode = option);
              widget.onChanged(_selection);
            }
          : null,
    );
    final trailing = widget.trailing;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (trailing == null)
          resolution
        else
          Row(
            children: [
              Expanded(child: resolution),
              const SizedBox(width: 12),
              Expanded(child: trailing),
            ],
          ),
        if (_mode == _Resolution.custom) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _sizeInput(
                  'Width',
                  'Ширина, пикс.',
                  _width,
                  (text) => setState(() => _width = text),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _sizeInput(
                  'Height',
                  'Высота, пикс.',
                  _height,
                  (text) => setState(() => _height = text),
                ),
              ),
            ],
          ),
          if (!_selection.isValid)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                widget.invalidMessage,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ],
    );
  }

  Widget _sizeInput(
    String keySuffix,
    String label,
    String initialValue,
    ValueChanged<String> onChanged,
  ) => TextFormField(
    key: ValueKey('${widget.fieldName}Resolution$keySuffix'),
    initialValue: initialValue,
    enabled: widget.enabled,
    keyboardType: TextInputType.number,
    decoration: InputDecoration(labelText: label),
    onChanged: (text) {
      onChanged(text);
      widget.onChanged(_selection);
    },
  );
}
