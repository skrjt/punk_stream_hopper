import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../desktop/desktop_controller.dart';
import '../l10n/strings.dart';

/// Shows the current single-use invitation while hosting.
class HostInvitationDialog extends StatefulWidget {
  const HostInvitationDialog({required this.controller, super.key});

  /// Source of invitation updates.
  final DesktopController controller;

  @override
  State<HostInvitationDialog> createState() => _HostInvitationDialogState();
}

/// Tracks feedback from copying the invitation.
class _HostInvitationDialogState extends State<HostInvitationDialog> {
  /// Latest clipboard result for this dialog.
  String? _copyMessage;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final invitation = widget.controller.hostInvitation;
      return AlertDialog(
        scrollable: true,
        title: Text(context.strings.invitationTitle),
        content: SizedBox(
          width: 440,
          child: invitation == null ? Text(context.strings.invitationExpired) : _buildInvitation(context, invitation),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.strings.done)),
          if (invitation != null)
            FilledButton.icon(
              onPressed: () => unawaited(_copy(invitation)),
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: Text(context.strings.copyInvitation),
            ),
        ],
      );
    },
  );

  /// Presents the available invitation or its unavailable state.
  Widget _buildInvitation(BuildContext context, String invitation) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(context.strings.shareInvitation),
        const SizedBox(height: 16),
        DecoratedBox(
          decoration: BoxDecoration(
            color: Theme.of(context).scaffoldBackgroundColor,
            border: Border.all(color: colors.outlineVariant),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: SelectableText(invitation, style: const TextStyle(fontFamily: 'Consolas')),
          ),
        ),
        if (_copyMessage case final message?) ...[const SizedBox(height: 12), Semantics(liveRegion: true, child: Text(message))],
      ],
    );
  }

  /// Copies the current code and reports the clipboard result.
  Future<void> _copy(String invitation) async {
    try {
      await Clipboard.setData(ClipboardData(text: invitation));
      if (mounted) setState(() => _copyMessage = context.strings.copied);
    } on PlatformException {
      if (mounted) {
        setState(() => _copyMessage = context.strings.copyManually);
      }
    }
  }
}
