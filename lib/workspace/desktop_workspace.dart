import 'package:material_ui/material_ui.dart';
import 'package:stream_core/stream_core.dart';

import '../desktop/desktop_controller.dart';
import '../desktop/paired_device.dart';
import '../l10n/strings.dart';
import 'device_platform_icon.dart';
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
    required this.onSelectSaved,
    required this.onForgetDevice,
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

  /// Connects to an offline peer, optionally editing its adapter first.
  final void Function(PairedDevice device, {required bool edit}) onSelectSaved;

  /// Asks before removing the local pairing.
  final void Function(String id, String name) onForgetDevice;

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

  /// Presents the workspace title.
  Widget _buildHeading(BuildContext context, bool wide) {
    final theme = Theme.of(context);
    return Column(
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
  }

  /// Arranges device and hosting controls for the available width.
  Widget _buildPanels(BuildContext context, bool wide) {
    final devices = WorkspacePanel(
      icon: Icons.dns_outlined,
      title: context.strings.networkDevices,
      subtitle: context.strings.selectDevice,
      children: [
        WorkspaceTile(
          accent: Theme.of(context).colorScheme.primary,
          child: TextButton.icon(
            onPressed: isBusy ? null : onAddDevice,
            style: TextButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            ),
            icon: const Icon(Icons.add_circle_outline_rounded, size: 21),
            label: Text(context.strings.addDevice, style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ),
        const SizedBox(height: 12),
        _buildDevices(context),
      ],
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
    final offline = controller.offlineDevices;
    if (devices.isEmpty && offline.isEmpty) {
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

    // Snapshot pairing state before sorting so both online and offline peers
    // use the same ordering, independent of discovery heartbeat order.
    final rows =
        <({String name, String? id, DiscoveredPeer? nearby, PairedDevice? saved})>[
          for (final device in devices) (name: device.name, id: controller.pairedDeviceId(device.address), nearby: device, saved: null),
          for (final device in offline) (name: device.name, id: device.id, nearby: null, saved: device),
        ]..sort((a, b) {
          if ((a.id == null) != (b.id == null)) return a.id == null ? 1 : -1;
          final order = a.name.toLowerCase().compareTo(b.name.toLowerCase());
          if (order != 0) return order;
          return (a.id ?? a.nearby!.address).compareTo(b.id ?? b.nearby!.address);
        });

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 320),
      child: ListView.separated(
        shrinkWrap: true,
        primary: false,
        itemCount: rows.length,
        separatorBuilder: (context, index) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          final row = rows[index];
          if (row.saved case final device?) {
            final waiting = controller.isWaking(device.id);
            final enabled = !isBusy && !waiting;
            return _deviceCard(
              context,
              name: device.name,
              platform: device.platform,
              waiting: waiting,
              pairedId: waiting ? null : device.id,
              onTap: enabled ? () => onSelectSaved(device, edit: false) : null,
              trailing: waiting
                  ? IconButton(tooltip: context.strings.cancel, onPressed: controller.cancelWake, icon: const Icon(Icons.close_rounded))
                  : IconButton(
                      tooltip: context.strings.wakeAddress,
                      icon: const Icon(Icons.settings_rounded),
                      onPressed: enabled ? () => onSelectSaved(device, edit: true) : null,
                    ),
            );
          }
          final device = row.nearby!;
          return _deviceCard(
            context,
            name: device.name,
            address: device.address,
            platform: controller.platformFor(device.address),
            pairedId: row.id,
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

  /// Shows the discovery status alongside the device name.
  Widget _deviceCard(
    BuildContext context, {
    required String name,
    required VoidCallback? onTap,
    required Widget trailing,
    required String? platform,
    String? address,
    String? pairedId,
    bool waiting = false,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final online = address != null;
    final tint = online
        ? const Color(0xFF63DEAC)
        : waiting
        ? colors.primary
        : colors.outline;
    final status = online
        ? context.strings.deviceOnline
        : waiting
        ? context.strings.deviceWaking
        : context.strings.deviceOffline;
    return WorkspaceTile(
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        titleAlignment: ListTileTitleAlignment.center,
        horizontalTitleGap: 12,
        leading: DevicePlatformIcon(platform),
        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
        subtitle: Row(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(color: tint, shape: BoxShape.circle),
              child: const SizedBox.square(dimension: 8),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                [status, ?platformLabel(platform), ?address].join('  ·  '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
              ),
            ),
          ],
        ),
        trailing: pairedId == null
            ? trailing
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  trailing,
                  IconButton(
                    tooltip: context.strings.forgetDevice(name),
                    onPressed: isBusy ? null : () => onForgetDevice(pairedId, name),
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
                ],
              ),
        onTap: onTap,
      ),
    );
  }
}
