import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:stream_core/stream_core.dart';

import '../desktop/desktop_controller.dart';
import '../l10n/strings.dart';
import '../media/media_failure.dart';
import 'stream_profile_fields.dart';
import 'workspace_panel.dart';

/// Edits viewer preferences for the current connection.
class StreamSettingsDialog extends StatefulWidget {
  const StreamSettingsDialog({required this.controller, super.key});

  /// Target for confirmed settings.
  final DesktopController controller;

  /// Presents a modal draft without applying changes on dismissal.
  static Future<void> show(BuildContext context, DesktopController controller) => showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => StreamSettingsDialog(controller: controller),
  );

  @override
  State<StreamSettingsDialog> createState() => _StreamSettingsDialogState();
}

/// Holds uncommitted viewer preferences.
class _StreamSettingsDialogState extends State<StreamSettingsDialog> {
  /// Draft video quality or null for automatic mode.
  late StreamProfile? _profile = widget.controller.requestedStreamProfile;

  /// Whether the current resolution can be submitted.
  bool _profileIsValid = true;

  /// Draft overlay visibility.
  late bool _showDiagnostics = widget.controller.showStreamDiagnostics;

  /// Draft permission to share clipboard text.
  late bool _clipboardSyncEnabled = widget.controller.clipboardSyncEnabled;

  /// Draft preference for reduced background quality.
  late bool _reduceQualityWhenUnfocused = widget.controller.reduceQualityWhenUnfocused;

  /// Whether the host is processing a quality request.
  bool _isApplying = false;

  /// Latest application failure shown in the dialog.
  String? _error;

  /// Best available desktop geometry for fitting video.
  StreamDesktopSize? get _desktopSize => widget.controller.actualDesktopSize ?? widget.controller.requestedDesktopSize;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_isApplying,
    child: AlertDialog(
      scrollable: true,
      title: Text(context.strings.streamSettings),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            StreamProfileFields(
              initialProfile: _profile,
              desktopSize: _desktopSize,
              enabled: !_isApplying,
              onChanged: (video) => setState(() {
                _profileIsValid = video.isValid;
                _profile = video.resolve(_desktopSize);
              }),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.strings.syncClipboard),
              value: _clipboardSyncEnabled,
              onChanged: _isApplying ? null : (enabled) => setState(() => _clipboardSyncEnabled = enabled),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.strings.reduceQuality),
              value: _reduceQualityWhenUnfocused,
              onChanged: _isApplying ? null : (enabled) => setState(() => _reduceQualityWhenUnfocused = enabled),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.strings.showStatistics),
              value: _showDiagnostics,
              onChanged: _isApplying ? null : (visible) => setState(() => _showDiagnostics = visible),
            ),
            if (_error case final message?) WorkspaceMessage(message: message),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: _isApplying ? null : () => Navigator.of(context).pop(), child: Text(context.strings.cancel)),
        FilledButton(
          onPressed: _isApplying || !_profileIsValid ? null : () => unawaited(_apply()),
          child: Text(_isApplying ? context.strings.applying : context.strings.apply),
        ),
      ],
    ),
  );

  /// Commits local preferences after any requested quality change succeeds.
  Future<void> _apply() async {
    if (_isApplying || !_profileIsValid) return;
    final controller = widget.controller;
    setState(() {
      _isApplying = true;
      _error = null;
    });
    try {
      if (_profile != controller.requestedStreamProfile) {
        await controller.updateStreamProfile(_profile);
      }
      if (!mounted) return;
      controller.setShowStreamDiagnostics(_showDiagnostics);
      controller.setClipboardSyncEnabled(_clipboardSyncEnabled);
      controller.setReduceQualityWhenUnfocused(_reduceQualityWhenUnfocused);
      Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isApplying = false;
        _error = switch (error) {
          FixedResolutionError() => context.strings.nativeResolution,
          StateError() => context.strings.qualityRejected,
          TimeoutException() => context.strings.settingsTimeout,
          _ => context.strings.settingsFailure,
        };
      });
    }
  }
}
