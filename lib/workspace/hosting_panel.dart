import 'package:material_ui/material_ui.dart';

import '../desktop/host_display.dart';
import 'workspace_panel.dart';

class HostingPanel extends StatelessWidget {
  const HostingPanel({
    required this.isHosting,
    required this.supportsVirtualDisplays,
    required this.display,
    required this.onSelectDisplay,
    required this.isBusy,
    required this.onToggleHosting,
    required this.onOpenInvitation,
    super.key,
  });

  final bool isHosting;
  final bool supportsVirtualDisplays;
  final HostDisplay display;
  final ValueChanged<HostDisplay> onSelectDisplay;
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
      if (!isHosting && supportsVirtualDisplays) ...[
        _buildDisplaySelector(),
        const SizedBox(height: 12),
      ],
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: isHosting,
        onChanged: isBusy ? null : (_) => onToggleHosting(),
        title: Text(isHosting ? 'Остановить приём' : 'Включить приём'),
        subtitle: isHosting && supportsVirtualDisplays
            ? Text(display.label)
            : null,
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

  Widget _buildDisplaySelector() => InputDecorator(
    decoration: const InputDecoration(labelText: 'Источник захвата'),
    child: DropdownButtonHideUnderline(
      child: DropdownButton<HostDisplay>(
        value: display,
        isExpanded: true,
        isDense: true,
        items: [
          for (final source in HostDisplay.values)
            DropdownMenuItem(value: source, child: Text(source.label)),
        ],
        onChanged: isBusy
            ? null
            : (source) {
                if (source != null) onSelectDisplay(source);
              },
      ),
    ),
  );
}
