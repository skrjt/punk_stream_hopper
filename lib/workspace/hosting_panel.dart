import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../l10n/strings.dart';
import 'workspace_panel.dart';

/// Incoming connection controls for the local computer.
class HostingPanel extends StatelessWidget {
  const HostingPanel({
    required this.isHosting,
    required this.isBusy,
    required this.onToggleHosting,
    required this.onOpenInvitation,
    super.key,
  });

  /// Whether viewers may connect.
  final bool isHosting;

  /// Whether a pending command disables hosting changes.
  final bool isBusy;

  /// Requests a change in broadcast state.
  final VoidCallback onToggleHosting;

  /// Opens the active invitation.
  final VoidCallback onOpenInvitation;

  @override
  Widget build(BuildContext context) => WorkspacePanel(
    icon: Icons.screen_share_outlined,
    title: context.strings.allowConnections,
    subtitle: isHosting ? context.strings.confirmRequests : context.strings.enableRequests,
    children: [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: isHosting,
        onChanged: isBusy ? null : (_) => onToggleHosting(),
        title: Text(isHosting ? context.strings.stopHosting : context.strings.startHosting),
      ),
      if (isHosting) ...[
        if (defaultTargetPlatform == TargetPlatform.macOS) ...[
          const Divider(height: 16),
          Text(context.strings.backgroundHint),
          const SizedBox(height: 6),
          Text(context.strings.backgroundActive, style: Theme.of(context).textTheme.bodySmall),
        ],
        const SizedBox(height: 12),
        FilledButton.tonalIcon(
          onPressed: isBusy ? null : onOpenInvitation,
          icon: const Icon(Icons.key_rounded, size: 18),
          label: Text(context.strings.showInvitation),
        ),
      ],
    ],
  );
}
