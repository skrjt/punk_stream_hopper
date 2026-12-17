import 'package:material_ui/material_ui.dart';
import 'package:stream_core/stream_core.dart';

import '../l10n/strings.dart';
import 'device_platform_icon.dart';
import 'workspace_panel.dart';

/// The host explicitly grants screen viewing, input and future reconnection.
class PairingApprovalDialog extends StatelessWidget {
  const PairingApprovalDialog({required this.request, super.key});

  final PairingRequest request;

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final theme = Theme.of(context);
    return PopScope(
      canPop: false,
      child: AlertDialog(
        scrollable: true,
        title: Text(strings.connectionRequest),
        content: SizedBox(
          width: 404,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              WorkspaceTile(
                child: ListTile(
                  leading: DevicePlatformIcon(request.platform),
                  titleAlignment: ListTileTitleAlignment.center,
                  title: Text(request.name, style: theme.textTheme.titleMedium),
                  subtitle: Text('${platformLabel(request.platform) ?? strings.unknownPlatform}  ·  ${request.address}'),
                ),
              ),
              const SizedBox(height: 16),
              Text(strings.approvalAccess),
              const SizedBox(height: 10),
              Text(strings.approvalHint, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(strings.deny)),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: Text(strings.allow)),
        ],
      ),
    );
  }
}
