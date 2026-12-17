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

  /// Active viewer session.
  final DesktopController controller;

  /// Shows live controls for the active stream.
  static Future<void> show(BuildContext context, DesktopController controller) => showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => StreamSettingsDialog(controller: controller),
  );

  @override
  State<StreamSettingsDialog> createState() => _StreamSettingsDialogState();
}

/// Keeps the video editor responsive while the host confirms a profile.
class _StreamSettingsDialogState extends State<StreamSettingsDialog> {
  /// Latest video selection waiting for confirmation.
  StreamProfileSelection? _pending;

  /// Recreate the fields from the accepted profile after a rejection.
  Key _editorKey = UniqueKey();

  /// Latest application failure shown in the dialog.
  String? _error;

  DesktopController get _controller => widget.controller;

  bool get _updating => _pending != null;

  /// Best available desktop geometry for fitting video.
  StreamDesktopSize? get _desktopSize => _controller.actualDesktopSize ?? _controller.requestedDesktopSize;

  @override
  Widget build(BuildContext context) => Focus(
    autofocus: true,
    onKeyEvent: (_, event) {
      if (SessionShortcut.match(event, fullscreen: false) != SessionShortcut.cycleStatistics) {
        return KeyEventResult.ignored;
      }
      _controller.setStatisticsMode(_controller.statisticsMode.next);
      return KeyEventResult.handled;
    },
    child: ListenableBuilder(listenable: _controller, builder: (context, _) => _buildDialog(context)),
  );

  Widget _buildDialog(BuildContext context) => PopScope(
    canPop: !_updating,
    child: AlertDialog(
      scrollable: true,
      title: Text(context.strings.streamSettings),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_controller.fixedStreamProfile case final profile?)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('${profile.width} × ${profile.height} · ${profile.fps} FPS'),
                subtitle: Text(context.strings.nativeResolution),
              )
            else
              StreamProfileFields(
                key: _editorKey,
                initialProfile: _controller.requestedStreamProfile,
                monitorFps: _controller.automaticStreamFps,
                desktopSize: _desktopSize,
                onChanged: (video) => unawaited(_selectProfile(video)),
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.strings.syncClipboard),
              value: _controller.clipboardSyncEnabled,
              onChanged: _controller.setClipboardSyncEnabled,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.strings.hideLocalCursor),
              value: _controller.hideLocalCursor,
              onChanged: _controller.setHideLocalCursor,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.strings.reduceQuality),
              value: _controller.reduceQualityWhenUnfocused,
              onChanged: _controller.setReduceQualityWhenUnfocused,
            ),
            const Divider(height: 24),
            _buildStatisticsSelector(context),
            if (_error case final message?) WorkspaceMessage(message: message),
          ],
        ),
      ),
      actions: [
        if (_updating) const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
        FilledButton(onPressed: _updating ? null : () => Navigator.of(context).pop(), child: Text(context.strings.close)),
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
          selected: {_controller.statisticsMode},
          onSelectionChanged: (modes) => _controller.setStatisticsMode(modes.single),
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

  /// Only the latest valid edit needs to follow an in-flight request.
  Future<void> _selectProfile(StreamProfileSelection video) async {
    if (_updating) {
      _pending = video;
      return;
    }
    setState(() {
      _pending = video;
      _error = null;
    });
    while (_pending!.isValid) {
      final selection = _pending!;
      final profile = selection.resolve(_desktopSize, monitorFps: _controller.automaticStreamFps);
      if (profile == _controller.requestedStreamProfile) break;
      try {
        await _controller.updateStreamProfile(profile);
      } catch (error) {
        if (!mounted) return;
        if (_pending != selection) continue;
        _editorKey = UniqueKey();
        _error = switch (error) {
          FixedResolutionError() => context.strings.nativeResolution,
          StateError() => context.strings.qualityRejected,
          TimeoutException() => context.strings.settingsTimeout,
          _ => context.strings.settingsFailure,
        };
      }
      if (!mounted) return;
      if (_pending == selection) break;
    }
    setState(() => _pending = null);
  }
}
