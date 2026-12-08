import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'desktop_controller.dart';
import 'remote_input_surface.dart';
import 'workspace_panel.dart';

class RemoteDesktopView extends StatelessWidget {
  const RemoteDesktopView({
    required this.controller,
    required this.status,
    required this.onDisconnect,
    required this.onFullscreen,
    required this.onStopHosting,
    super.key,
  });

  final DesktopController controller;
  final String? status;
  final VoidCallback onDisconnect;
  final VoidCallback onFullscreen;
  final VoidCallback? onStopHosting;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fullscreen = controller.isFullscreen;
    final message = status;
    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (!fullscreen || event.logicalKey != LogicalKeyboardKey.escape) {
          return KeyEventResult.ignored;
        }
        if (event is KeyDownEvent) onFullscreen();
        return KeyEventResult.handled;
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildToolbar(context, fullscreen),
          if (message != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
              child: WorkspaceMessage(message: message),
            ),
          Expanded(
            child: Padding(
              padding: fullscreen
                  ? EdgeInsets.zero
                  : const EdgeInsets.fromLTRB(18, 8, 18, 0),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(fullscreen ? 0 : 14),
                child: RemoteInputSurface(controller: controller),
              ),
            ),
          ),
          if (!fullscreen)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Text(
                'Щёлкните по кадру, чтобы передать клавиатуру. Ctrl+Shift+F12 вернёт её в приложение.',
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildToolbar(BuildContext context, bool fullscreen) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(
          bottom: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: fullscreen ? 12 : 18,
          vertical: fullscreen ? 4 : 9,
        ),
        child: Row(
          children: [
            const Icon(Icons.circle, size: 9, color: Color(0xFF7BE0B5)),
            const SizedBox(width: 11),
            Expanded(
              child: Text(
                fullscreen
                    ? 'Удалённый стол · Esc — выход'
                    : 'Удалённый рабочий стол',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (controller.hostInvitation != null)
              TextButton.icon(
                onPressed: onStopHosting,
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: const Text('Остановить приём'),
              ),
            IconButton(
              tooltip: fullscreen
                  ? 'Выйти из полноэкранного режима'
                  : 'На весь экран',
              onPressed: onFullscreen,
              icon: Icon(
                fullscreen
                    ? Icons.fullscreen_exit_rounded
                    : Icons.fullscreen_rounded,
              ),
            ),
            const SizedBox(width: 6),
            IconButton(
              tooltip: 'Завершить сеанс',
              color: theme.colorScheme.error,
              onPressed: onDisconnect,
              icon: const Icon(Icons.link_off_rounded),
            ),
          ],
        ),
      ),
    );
  }
}
