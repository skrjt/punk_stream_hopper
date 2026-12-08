import 'package:material_ui/material_ui.dart';

import 'workspace_panel.dart';

/// Запрашиваемые параметры захвата на принимающем компьютере
enum StreamQuality {
  /// 1080p при 30 кадрах в секунду
  balanced('Баланс', 1920, 1080, 30),

  /// 1080p при 60 кадрах в секунду
  smooth('Плавность', 1920, 1080, 60),

  /// 1440p при 30 кадрах в секунду
  detail('Чёткий текст', 2560, 1440, 30);

  const StreamQuality(this.label, this.width, this.height, this.fps);

  final String label;
  final int width;
  final int height;
  final int fps;

  String get description => '${height}p · $fps FPS';
}

class HostingPanel extends StatelessWidget {
  const HostingPanel({
    required this.isHosting,
    required this.quality,
    required this.onSelectQuality,
    required this.isBusy,
    required this.onToggleHosting,
    required this.onOpenInvitation,
    super.key,
  });

  final bool isHosting;
  final StreamQuality quality;
  final ValueChanged<StreamQuality> onSelectQuality;
  final bool isBusy;
  final VoidCallback onToggleHosting;
  final VoidCallback onOpenInvitation;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return WorkspacePanel(
      icon: Icons.screen_share_outlined,
      title: 'Доступ к этому ПК',
      subtitle: isHosting
          ? 'На другом ПК нажмите «Добавить ПК» и введите код подключения.'
          : 'Включите приём, чтобы создать одноразовый код для другого компьютера.',
      children: [
        if (!isHosting) ...[
          Text('Качество потока', style: theme.textTheme.titleSmall),
          const SizedBox(height: 10),
          for (final preset in StreamQuality.values)
            _buildPreset(context, preset),
          const SizedBox(height: 17),
          FilledButton.tonalIcon(
            onPressed: isBusy ? null : onToggleHosting,
            icon: const Icon(Icons.power_settings_new_rounded, size: 18),
            label: const Text('Включить приём'),
          ),
        ] else ...[
          Row(
            children: [
              const Icon(
                Icons.check_circle_outline_rounded,
                size: 18,
                color: Color(0xFF7BE0B5),
              ),
              const SizedBox(width: 8),
              Expanded(child: Text('Приём включён · ${quality.description}')),
            ],
          ),
          const SizedBox(height: 12),
          FilledButton.tonalIcon(
            onPressed: isBusy ? null : onOpenInvitation,
            icon: const Icon(Icons.key_rounded, size: 18),
            label: const Text('Показать приглашение'),
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            onPressed: isBusy ? null : onToggleHosting,
            icon: const Icon(Icons.stop_circle_outlined, size: 18),
            label: const Text('Остановить приём'),
          ),
        ],
      ],
    );
  }

  Widget _buildPreset(BuildContext context, StreamQuality preset) {
    final theme = Theme.of(context);
    final selected = quality == preset;
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Semantics(
        selected: selected,
        child: Material(
          color: selected
              ? colors.primary.withValues(alpha: 0.13)
              : colors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: selected
                  ? colors.primary.withValues(alpha: 0.65)
                  : colors.outlineVariant,
            ),
          ),
          child: ListTile(
            dense: true,
            selected: selected,
            leading: Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 18,
            ),
            title: Text(
              preset.label,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Text(preset.description),
            onTap: isBusy ? null : () => onSelectQuality(preset),
          ),
        ),
      ),
    );
  }
}
