import 'package:material_ui/material_ui.dart';
import 'package:stream_core/stream_core.dart';

import '../desktop/desktop_controller.dart';
import '../l10n/strings.dart';
import 'hosting_panel.dart';
import 'workspace_panel.dart';

/// Device selection and hosting controls for a disconnected viewer.
class DesktopWorkspace extends StatelessWidget {
  const DesktopWorkspace({
    required this.controller,
    required this.languageMenu,
    required this.status,
    required this.onAddDevice,
    required this.onSelectDevice,
    required this.onConfigureDevice,
    required this.isBusy,
    required this.onToggleHosting,
    required this.onOpenInvitation,
    super.key,
  });

  /// Source of discovery and hosting state.
  final DesktopController controller;

  /// Language selector for the workspace header.
  final Widget languageMenu;

  /// Feedback displayed above the device panels.
  final String? status;

  /// Opens manual connection setup.
  final VoidCallback onAddDevice;

  /// Requests a connection to a selected host.
  final ValueChanged<DiscoveredPeer> onSelectDevice;

  /// Opens settings for a discovered host.
  final ValueChanged<DiscoveredPeer> onConfigureDevice;

  /// Whether a pending command prevents new actions.
  final bool isBusy;

  /// Requests a change in incoming availability.
  final VoidCallback onToggleHosting;

  /// Displays the current broadcast invitation.
  final VoidCallback onOpenInvitation;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final colors = Theme.of(context).colorScheme;
      final wide = constraints.maxWidth >= 900;
      return DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(center: Alignment(0.9, -1.15), radius: 1.12, colors: [Color(0xFF35244B), Color(0xFF100E19)]),
        ),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(wide ? 52 : 20, 26, wide ? 52 : 20, 36),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1320),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeader(context),
                  const SizedBox(height: 17),
                  Divider(color: colors.outlineVariant),
                  SizedBox(height: wide ? 35 : 22),
                  _buildHeading(context, wide),
                  const SizedBox(height: 24),
                  if (status case final message?) ...[WorkspaceMessage(message: message), const SizedBox(height: 16)],
                  _buildPanels(context, wide),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  /// Identifies the local device.
  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        WorkspaceIcon(icon: Icons.connected_tv_rounded, color: theme.colorScheme.primary),
        const SizedBox(width: 11),
        Expanded(
          child: Text(
            'Punk Stream Hopper',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
          ),
        ),
        Expanded(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              languageMenu,
              const SizedBox(width: 8),
              Flexible(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surface,
                    border: Border.all(color: theme.colorScheme.outlineVariant),
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.laptop_windows_outlined, size: 15),
                        const SizedBox(width: 8),
                        Flexible(child: Text(controller.localName, maxLines: 1, overflow: TextOverflow.ellipsis)),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Presents the workspace title and manual connection action.
  Widget _buildHeading(BuildContext context, bool wide) {
    final theme = Theme.of(context);
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.strings.devices,
          style: theme.textTheme.displayMedium?.copyWith(
            fontWeight: FontWeight.w700,
            fontSize: wide ? 54 : 39,
            height: 1.12,
            letterSpacing: -1.5,
          ),
        ),
        const SizedBox(height: 8),
        Text(context.strings.devicesHint, style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
      ],
    );
    final addDevice = FilledButton.icon(
      onPressed: isBusy ? null : onAddDevice,
      icon: const Icon(Icons.add_rounded, size: 20),
      label: Text(context.strings.addDevice),
    );
    if (wide) {
      return Row(
        children: [
          Expanded(child: heading),
          const SizedBox(width: 20),
          addDevice,
        ],
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [heading, const SizedBox(height: 15), addDevice]);
  }

  /// Arranges device and hosting controls for the available width.
  Widget _buildPanels(BuildContext context, bool wide) {
    final devices = WorkspacePanel(
      icon: Icons.dns_outlined,
      title: context.strings.networkDevices,
      subtitle: context.strings.selectDevice,
      children: [_buildDevices(context)],
    );
    final hosting = HostingPanel(
      isHosting: controller.hostInvitation != null,
      isBusy: isBusy,
      onToggleHosting: onToggleHosting,
      onOpenInvitation: onOpenInvitation,
    );
    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 5, child: devices),
          const SizedBox(width: 20),
          Expanded(flex: 4, child: hosting),
        ],
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [devices, const SizedBox(height: 16), hosting]);
  }

  /// Presents nearby hosts and their available actions.
  Widget _buildDevices(BuildContext context) {
    final theme = Theme.of(context);
    final devices = controller.devices;
    if (devices.isEmpty) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xFF14111E),
          border: Border.all(color: theme.colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          child: Row(
            children: [
              WorkspaceIcon(icon: Icons.sensors_outlined, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(context.strings.noDevices, style: theme.textTheme.titleSmall),
                    const SizedBox(height: 4),
                    Text(context.strings.enableHostingHint),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 230),
      child: ListView.separated(
        shrinkWrap: true,
        primary: false,
        itemCount: devices.length,
        separatorBuilder: (context, index) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final device = devices[index];
          return ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 6),
            leading: const Icon(Icons.computer_outlined),
            title: Text(device.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(device.address, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: controller.isTrustedDiscovered(device.address)
                ? IconButton(
                    tooltip: context.strings.deviceOptions(device.name),
                    onPressed: isBusy ? null : () => onConfigureDevice(device),
                    icon: const Icon(Icons.settings_rounded),
                  )
                : const Icon(Icons.chevron_right_rounded),
            onTap: isBusy ? null : () => onSelectDevice(device),
          );
        },
      ),
    );
  }
}
