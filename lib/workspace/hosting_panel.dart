import 'package:material_ui/material_ui.dart';

import 'workspace_panel.dart';

class HostingPanel extends StatelessWidget {
  const HostingPanel({
    required this.isHosting,
    required this.isBusy,
    required this.onToggleHosting,
    required this.onOpenInvitation,
    super.key,
  });

  final bool isHosting;
  final bool isBusy;
  final VoidCallback onToggleHosting;
  final VoidCallback onOpenInvitation;

  @override
  Widget build(BuildContext context) => WorkspacePanel(
    icon: Icons.screen_share_outlined,
    title: 'Разрешить подключения к этому ПК',
    subtitle: isHosting
        ? 'Подтверждайте запросы от устройств в локальной сети.'
        : 'Включите приём, чтобы другие устройства могли запросить доступ.',
    children: [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: isHosting,
        onChanged: isBusy ? null : (_) => onToggleHosting(),
        title: Text(isHosting ? 'Остановить приём' : 'Включить приём'),
      ),
      if (isHosting) ...[
        const SizedBox(height: 12),
        FilledButton.tonalIcon(
          onPressed: isBusy ? null : onOpenInvitation,
          icon: const Icon(Icons.key_rounded, size: 18),
          label: const Text('Показать приглашение'),
        ),
      ],
    ],
  );
}
