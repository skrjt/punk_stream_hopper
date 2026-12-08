import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'desktop_controller.dart';

class HostInvitationDialog extends StatefulWidget {
  const HostInvitationDialog({required this.controller, super.key});

  final DesktopController controller;

  @override
  State<HostInvitationDialog> createState() => _HostInvitationDialogState();
}

class _HostInvitationDialogState extends State<HostInvitationDialog> {
  String? _copyMessage;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final invitation = widget.controller.hostInvitation;
      return AlertDialog(
        scrollable: true,
        title: const Text('Приглашение для подключения'),
        content: SizedBox(
          width: 440,
          child: invitation == null
              ? const Text('Приглашение больше недоступно.')
              : _buildInvitation(context, invitation),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Готово'),
          ),
          if (invitation != null)
            FilledButton.icon(
              onPressed: () => unawaited(_copy(invitation)),
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('Скопировать приглашение'),
            ),
        ],
      );
    },
  );

  Widget _buildInvitation(BuildContext context, String invitation) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Передайте этот одноразовый код устройству, которому хотите дать доступ к экрану и управлению.',
        ),
        const SizedBox(height: 16),
        DecoratedBox(
          decoration: BoxDecoration(
            color: Theme.of(context).scaffoldBackgroundColor,
            border: Border.all(color: colors.outlineVariant),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: SelectableText(
              invitation,
              style: const TextStyle(fontFamily: 'Consolas'),
            ),
          ),
        ),
        if (_copyMessage case final message?) ...[
          const SizedBox(height: 12),
          Semantics(liveRegion: true, child: Text(message)),
        ],
      ],
    );
  }

  Future<void> _copy(String invitation) async {
    try {
      await Clipboard.setData(ClipboardData(text: invitation));
      if (mounted) setState(() => _copyMessage = 'Приглашение скопировано');
    } on PlatformException {
      if (mounted) {
        setState(
          () => _copyMessage = 'Код можно выделить и скопировать вручную',
        );
      }
    }
  }
}
