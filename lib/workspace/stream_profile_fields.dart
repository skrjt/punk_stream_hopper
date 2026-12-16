import 'package:material_ui/material_ui.dart';
import 'package:stream_core/stream_core.dart';

import '../l10n/strings.dart';

/// Preset and editable desktop resolutions.
enum _Resolution {
  /// Use the current display dimensions.
  automatic(null),

  /// Full HD widescreen.
  hd('1080p', (width: 1920, height: 1080)),

  /// Quad HD widescreen.
  qhd('1440p', (width: 2560, height: 1440)),

  /// Ultra HD widescreen.
  uhd('4K', (width: 3840, height: 2160)),

  /// Dual QHD ultrawide.
  ultrawideLarge('5120 × 1440', (width: 5120, height: 1440)),

  /// 4096-pixel ultrawide.
  ultrawide4096('4096 × 1152', (width: 4096, height: 1152)),

  /// Dual Full HD ultrawide.
  ultrawideMedium('3840 × 1080', (width: 3840, height: 1080)),

  /// 2560-pixel ultrawide.
  ultrawideSmall('2560 × 720', (width: 2560, height: 720)),

  /// Enter a custom pixel size.
  custom(null);

  const _Resolution(this.label, [this.size]);

  /// Preset caption or null for context-specific automatic text.
  final String? label;

  /// Fixed dimensions when the preset defines them.
  final StreamDesktopSize? size;

  /// Selects the matching preset or keeps custom dimensions editable.
  static _Resolution forSize(StreamDesktopSize? size) {
    if (size == null) return automatic;
    return values.firstWhere((resolution) => resolution.size == size, orElse: () => custom);
  }
}

/// Frame rate choices for the video encoder.
enum _FrameRate {
  /// Adapt to network conditions.
  automatic(null),

  /// Follow the viewer monitor refresh rate.
  monitor(null),

  /// 30 frames per second.
  fps30(30),

  /// 60 frames per second.
  fps60(60),

  /// 90 frames per second.
  fps90(90),

  /// 120 frames per second.
  fps120(120);

  const _FrameRate(this.fps);

  /// Fixed FPS or null for a contextual choice.
  final int? fps;

  /// Caption shown in the frame rate selector.
  String label(BuildContext context) => switch (this) {
    automatic => context.strings.automatic,
    monitor => context.strings.matchRefresh,
    _ => '$fps FPS',
  };
}

/// Optional dimensions together with input validity.
typedef _ResolutionSelection = ({StreamDesktopSize? size, bool isValid});

/// Video settings before resolving automatic dimensions.
class StreamProfileSelection {
  const StreamProfileSelection({this.size, this.fps, this.matchMonitorRate = false, this.isValid = true});

  /// Explicit video bounds in pixels.
  final StreamDesktopSize? size;

  /// Explicit frame rate in frames per second.
  final int? fps;

  /// Follow the monitor containing the viewer when the connection starts.
  final bool matchMonitorRate;

  /// Whether custom input satisfies the stream constraints.
  final bool isValid;

  /// Resolves a manual profile or returns null for fully automatic quality.
  StreamProfile? resolve(StreamDesktopSize? desktop, {int? monitorFps}) {
    final requestedRate = matchMonitorRate ? monitorFps : fps;
    if (size == null && requestedRate == null) return null;
    final rate = requestedRate ?? automaticStreamProfile.fps;
    final resolution = size;
    if (resolution == null) {
      return StreamGeometry.viewerProfile(
        width: (desktop?.width ?? automaticStreamProfile.width).toDouble(),
        height: (desktop?.height ?? automaticStreamProfile.height).toDouble(),
        fps: rate,
      );
    }
    return (width: resolution.width, height: resolution.height, fps: rate);
  }
}

/// Desktop sizing controls with physical pixel validation.
class StreamDesktopSizeFields extends StatelessWidget {
  const StreamDesktopSizeFields({required this.viewerSize, required this.enabled, required this.onChanged, super.key});

  /// Physical display size used to initialize custom input.
  final StreamDesktopSize viewerSize;

  /// Whether the size can currently be edited.
  final bool enabled;

  /// Receives the selected size and its validity.
  final void Function(StreamDesktopSize? size, bool isValid) onChanged;

  @override
  Widget build(BuildContext context) => _ResolutionFields(
    fieldName: 'desktop',
    dropdownKey: const ValueKey('connectionDesktopResolution'),
    label: context.strings.desktopResolution,
    automaticLabel: context.strings.matchMonitor,
    customSize: viewerSize,
    enabled: enabled,
    validate: StreamGeometry.isValidDesktop,
    invalidMessage: context.strings.invalidDesktop,
    onChanged: (selection) => onChanged(selection.size, selection.isValid),
  );
}

/// Editable resolution and frame rate for a remote stream.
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

  /// Quality displayed when editing begins.
  final StreamProfile? initialProfile;

  /// Desktop geometry used for custom video dimensions.
  final StreamDesktopSize? desktopSize;

  /// Whether quality changes are allowed.
  final bool enabled;

  /// Whether frame rates above standard video rates are available.
  final bool allowHighFrameRate;

  /// Supported rate derived from the display mode.
  final int? monitorFps;

  /// Receives draft quality and validity after each edit.
  final ValueChanged<StreamProfileSelection> onChanged;

  @override
  State<StreamProfileFields> createState() => _StreamProfileFieldsState();
}

/// Combines resolution and frame rate selections.
class _StreamProfileFieldsState extends State<StreamProfileFields> {
  /// Video dimensions at the start of editing.
  late final StreamDesktopSize? _initialSize = switch (widget.initialProfile) {
    (width: final width, height: final height, fps: _) => (width: width, height: height),
    null => null,
  };

  /// Latest resolution choice and validation result.
  late _ResolutionSelection _resolution = (size: _initialSize, isValid: true);

  /// Selected frame rate policy.
  late _FrameRate _frameRate = _FrameRate.values.firstWhere(
    (rate) => rate.fps == widget.initialProfile?.fps,
    orElse: () => _FrameRate.automatic,
  );

  @override
  Widget build(BuildContext context) => _ResolutionFields(
    fieldName: 'video',
    dropdownKey: const ValueKey('streamVideoResolution'),
    label: context.strings.resolution,
    automaticLabel: context.strings.matchDesktop,
    initialSize: _initialSize,
    customSize: widget.desktopSize ?? (width: automaticStreamQuality.width, height: automaticStreamQuality.height),
    enabled: widget.enabled,
    validate: (size) => StreamGeometry.isValidProfile((width: size.width, height: size.height, fps: automaticStreamProfile.fps)),
    invalidMessage: context.strings.invalidVideo,
    onChanged: (selection) {
      _resolution = selection;
      _notify();
    },
    trailing: DropdownButtonFormField<_FrameRate>(
      key: const ValueKey('streamVideoFrameRate'),
      initialValue: _frameRate,
      decoration: InputDecoration(labelText: context.strings.frameRate),
      isExpanded: true,
      items: [
        for (final rate in _FrameRate.values)
          if (rate == _frameRate ||
              (rate == _FrameRate.monitor ? widget.monitorFps != null : widget.allowHighFrameRate || (rate.fps ?? 0) <= 60))
            DropdownMenuItem(
              value: rate,
              child: Text(
                rate == _FrameRate.monitor && widget.monitorFps != null
                    ? '${rate.label(context)} (${widget.monitorFps} FPS)'
                    : rate.label(context),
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

  /// Publishes a complete draft with the monitor rate resolved.
  void _notify() => widget.onChanged(
    StreamProfileSelection(
      size: _resolution.size,
      fps: _frameRate.fps,
      matchMonitorRate: _frameRate == _FrameRate.monitor,
      isValid: _resolution.isValid,
    ),
  );
}

/// Shared resolution editor for desktop and video dimensions.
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

  /// Prefix identifying the editable dimension fields.
  final String fieldName;

  /// Stable identity for the resolution selector.
  final Key dropdownKey;

  /// Caption for the dimension selector.
  final String label;

  /// Contextual description of automatic sizing.
  final String automaticLabel;

  /// Current dimensions when editing begins.
  final StreamDesktopSize? initialSize;

  /// Initial values for custom width and height.
  final StreamDesktopSize customSize;

  /// Whether resolution controls accept edits.
  final bool enabled;

  /// Checks dimensions against the active sizing policy.
  final bool Function(StreamDesktopSize) validate;

  /// Guidance shown for invalid custom dimensions.
  final String invalidMessage;

  /// Receives the current size and validity.
  final ValueChanged<_ResolutionSelection> onChanged;

  /// Optional control displayed beside the resolution selector.
  final Widget? trailing;

  @override
  State<_ResolutionFields> createState() => _ResolutionFieldsState();
}

/// Preserves custom input while switching presets.
class _ResolutionFieldsState extends State<_ResolutionFields> {
  /// Active preset or custom entry mode.
  late _Resolution _mode = _Resolution.forSize(widget.initialSize);

  /// Unparsed horizontal pixel count.
  late String _width = (widget.initialSize ?? widget.customSize).width.toString();

  /// Unparsed vertical pixel count.
  late String _height = (widget.initialSize ?? widget.customSize).height.toString();

  /// Parsed size and validation result for the active selection.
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
              option == _Resolution.custom ? context.strings.customResolution : option.label ?? widget.automaticLabel,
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
              Expanded(child: _sizeInput('Width', context.strings.pixelWidth, _width, (text) => setState(() => _width = text))),
              const SizedBox(width: 12),
              Expanded(child: _sizeInput('Height', context.strings.pixelHeight, _height, (text) => setState(() => _height = text))),
            ],
          ),
          if (!_selection.isValid)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                widget.invalidMessage,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ],
    );
  }

  /// Edits one dimension and publishes the resulting size.
  Widget _sizeInput(String keySuffix, String label, String initialValue, ValueChanged<String> onChanged) => TextFormField(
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
