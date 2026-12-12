import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:stream_core/stream_core.dart';

import 'desktop_controller.dart';
import 'stream_profile_fields.dart';
import 'workspace_panel.dart';

Future<void> showStreamSettings(
  BuildContext context,
  DesktopController controller,
) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _StreamSettingsDialog(controller: controller),
);

class _StreamSettingsDialog extends StatefulWidget {
  const _StreamSettingsDialog({required this.controller});

  final DesktopController controller;

  @override
  State<_StreamSettingsDialog> createState() => _StreamSettingsDialogState();
}

class _StreamSettingsDialogState extends State<_StreamSettingsDialog> {
  late StreamProfile? _profile = widget.controller.requestedStreamProfile;
  bool _profileIsValid = true;
  late bool _showDiagnostics = widget.controller.showStreamDiagnostics;
  late bool _clipboardSyncEnabled = widget.controller.clipboardSyncEnabled;
  late bool _reduceQualityWhenUnfocused =
      widget.controller.reduceQualityWhenUnfocused;
  bool _isApplying = false;
  String? _error;

  StreamDesktopSize? get _desktopSize =>
      widget.controller.actualDesktopSize ??
      widget.controller.requestedDesktopSize;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_isApplying,
    child: AlertDialog(
      scrollable: true,
      title: const Text('Настройки стрима'),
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
              title: const Text('Синхронизировать буфер обмена'),
              value: _clipboardSyncEnabled,
              onChanged: _isApplying
                  ? null
                  : (enabled) =>
                        setState(() => _clipboardSyncEnabled = enabled),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Снижать качество вне фокуса'),
              value: _reduceQualityWhenUnfocused,
              onChanged: _isApplying
                  ? null
                  : (enabled) =>
                        setState(() => _reduceQualityWhenUnfocused = enabled),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Показывать статистику стрима'),
              value: _showDiagnostics,
              onChanged: _isApplying
                  ? null
                  : (visible) => setState(() => _showDiagnostics = visible),
            ),
            if (_error case final message?) WorkspaceMessage(message: message),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isApplying ? null : () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _isApplying || !_profileIsValid
              ? null
              : () => unawaited(_apply()),
          child: Text(_isApplying ? 'Применение…' : 'Применить'),
        ),
      ],
    ),
  );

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
          StateError(:final message) => message,
          TimeoutException() => 'Хост не ответил на запрос изменения качества.',
          _ => 'Не удалось изменить качество стрима.',
        };
      });
    }
  }
}
