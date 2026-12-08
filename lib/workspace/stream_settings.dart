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
  late bool _showDiagnostics = widget.controller.showStreamDiagnostics;
  late bool _reduceQualityWhenUnfocused =
      widget.controller.reduceQualityWhenUnfocused;
  bool _isApplying = false;
  String? _error;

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
              enabled: !_isApplying,
              onChanged: (profile) => setState(() => _profile = profile),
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
          onPressed: _isApplying ? null : () => unawaited(_apply()),
          child: Text(_isApplying ? 'Применение…' : 'Применить'),
        ),
      ],
    ),
  );

  Future<void> _apply() async {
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
