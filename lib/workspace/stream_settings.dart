import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:stream_core/stream_core.dart';

import '../desktop/desktop_controller.dart';
import '../l10n/strings.dart';
import '../media/media_failure.dart';
import 'session_shortcut.dart';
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

  /// Draft overlay detail level.
  late StreamStatisticsMode _statisticsMode = widget.controller.statisticsMode;

  /// Draft permission to share clipboard text.
  late bool _clipboardSyncEnabled = widget.controller.clipboardSyncEnabled;

  /// Draft cursor preference for streams with a visible host pointer.
  late bool _hideLocalCursor = widget.controller.hideLocalCursor;

  /// Draft preference for reduced background quality.
  late bool _reduceQualityWhenUnfocused = widget.controller.reduceQualityWhenUnfocused;

  /// Whether the host is processing a quality request.
  bool _isApplying = false;

  /// Latest application failure shown in the dialog.
  String? _error;

  /// Best available desktop geometry for fitting video.
  StreamDesktopSize? get _desktopSize => widget.controller.actualDesktopSize ?? widget.controller.requestedDesktopSize;

  @override
  Widget build(BuildContext context) => Focus(
    autofocus: true,
    onKeyEvent: (_, event) {
      if (_isApplying || SessionShortcut.match(event, fullscreen: false) != SessionShortcut.cycleStatistics) {
        return KeyEventResult.ignored;
      }
      setState(() => _statisticsMode = _statisticsMode.next);
      return KeyEventResult.handled;
    },
    child: _buildDialog(context),
  );

  /// Shows the draft values until the viewer applies or discards them.
  Widget _buildDialog(BuildContext context) => PopScope(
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
              monitorFps: widget.controller.automaticStreamFps,
              desktopSize: _desktopSize,
              enabled: !_isApplying,
              onChanged: (video) => setState(() {
                _profileIsValid = video.isValid;
                _profile = video.resolve(_desktopSize, monitorFps: widget.controller.automaticStreamFps);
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
              title: Text(context.strings.hideLocalCursor),
              value: _hideLocalCursor,
              onChanged: _isApplying ? null : (enabled) => setState(() => _hideLocalCursor = enabled),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.strings.reduceQuality),
              value: _reduceQualityWhenUnfocused,
              onChanged: _isApplying ? null : (enabled) => setState(() => _reduceQualityWhenUnfocused = enabled),
            ),
            const Divider(height: 24),
            _buildStatisticsSelector(context),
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

  /// Presents the overlay modes and their keyboard binding together.
  Widget _buildStatisticsSelector(BuildContext context) {
    final theme = Theme.of(context);
    final strings = context.strings;
    final shortcut = SessionShortcut.cycleStatistics.activator;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(strings.streamStatistics, style: theme.textTheme.titleMedium),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (shortcut.shift) ...[
                  _keyLabel(theme, 'Shift'),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    child: Text('+', style: theme.textTheme.labelSmall),
                  ),
                ],
                _keyLabel(theme, shortcut.trigger.keyLabel),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),
        SegmentedButton<StreamStatisticsMode>(
          expandedInsets: EdgeInsets.zero,
          showSelectedIcon: false,
          style: SegmentedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            selectedBackgroundColor: theme.colorScheme.primary,
            selectedForegroundColor: theme.colorScheme.onPrimary,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          segments: [
            for (final mode in StreamStatisticsMode.values)
              ButtonSegment(
                value: mode,
                label: Text(switch (mode) {
                  StreamStatisticsMode.full => strings.statisticsFull,
                  StreamStatisticsMode.compact => strings.statisticsCompact,
                  StreamStatisticsMode.hidden => strings.statisticsHidden,
                }),
              ),
          ],
          selected: {_statisticsMode},
          onSelectionChanged: _isApplying ? null : (modes) => setState(() => _statisticsMode = modes.single),
        ),
      ],
    );
  }

  /// A keycap matching the session toolbar colors.
  Widget _keyLabel(ThemeData theme, String label) => DecoratedBox(
    decoration: BoxDecoration(
      color: theme.colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: theme.colorScheme.outline),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      child: Text(label, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurface)),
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
      controller.setStatisticsMode(_statisticsMode);
      controller.setClipboardSyncEnabled(_clipboardSyncEnabled);
      controller.setHideLocalCursor(_hideLocalCursor);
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
