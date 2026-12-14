import 'package:material_ui/material_ui.dart';

/// Shared layout for a titled workspace section.
class WorkspacePanel extends StatelessWidget {
  const WorkspacePanel({required this.icon, required this.title, required this.subtitle, required this.children, super.key});

  /// Symbol identifying the section.
  final IconData icon;

  /// Primary heading.
  final String title;

  /// Context displayed beneath the heading.
  final String subtitle;

  /// Section contents in display order.
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surface,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                WorkspaceIcon(icon: icon, color: theme.colorScheme.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(title, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                ),
              ],
            ),
            const SizedBox(height: 11),
            Text(subtitle, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            const SizedBox(height: 20),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// Consistently sized symbol for a workspace action.
class WorkspaceIcon extends StatelessWidget {
  const WorkspaceIcon({required this.icon, required this.color, super.key});

  /// Symbol representing the action.
  final IconData icon;

  /// Foreground tint.
  final Color color;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(color: color.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(12)),
    child: SizedBox.square(dimension: 42, child: Icon(icon, size: 21, color: color)),
  );
}

/// Inline feedback for workspace and dialog actions.
class WorkspaceMessage extends StatelessWidget {
  const WorkspaceMessage({required this.message, super.key});

  /// User-facing feedback text.
  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(color: colors.primary.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.info_outline_rounded, color: colors.primary, size: 18),
              const SizedBox(width: 10),
              Expanded(child: Text(message)),
            ],
          ),
        ),
      ),
    );
  }
}
