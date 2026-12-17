import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:stream_core/stream_core.dart';

import '../desktop/desktop_controller.dart';
import '../desktop/paired_device.dart';
import '../desktop/viewer_display.dart';
import '../l10n/strings.dart';
import '../platform/macos_desktop_controls.dart';
import 'desktop_workspace.dart';
import 'host_invitation_dialog.dart';
import 'pairing_approval_dialog.dart';
import 'pairing_dialog.dart';
import 'remote_desktop_view.dart';
import 'wake_device_dialog.dart';

/// Switches between the device workspace and the active remote desktop.
class DesktopPage extends StatefulWidget {
  const DesktopPage({required this.controller, required this.languageMenu, super.key});

  /// Source of session state and user commands.
  final DesktopController controller;

  /// Language selector for the workspace header.
  final Widget languageMenu;

  @override
  State<DesktopPage> createState() => _DesktopPageState();
}

/// Owns transient commands and incoming approval prompts.
class _DesktopPageState extends State<DesktopPage> {
  /// Only the macOS window can remain available in the Dock after closing.
  final _macWindow = defaultTargetPlatform == TargetPlatform.macOS;

  /// Latest local failure that takes precedence over session feedback.
  DesktopStatus? _commandError;

  /// Whether workspace commands should be disabled.
  bool _isCommandInProgress = false;

  /// Route associated with the current approval request.
  DialogRoute<bool>? _pairingPrompt;

  /// Request represented by the displayed prompt.
  PairingRequest? _shownPairingRequest;

  /// Controller to which the current decision belongs.
  DesktopController? _pairingOwner;

  /// Only alert the Dock once, even when discovery updates before a frame.
  PairingRequest? _announcedRequest;

  /// Whether a post-frame prompt update is already pending.
  bool _pairingUpdateScheduled = false;

  /// Current command target after widget replacement.
  DesktopController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    if (_macWindow) MacOsDesktopControls.setHostCloseHandler(_confirmHostClose);
    _controller.addListener(_schedulePairingPrompt);
    _schedulePairingPrompt();
  }

  @override
  void didUpdateWidget(covariant DesktopPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.controller, _controller)) return;
    oldWidget.controller.removeListener(_schedulePairingPrompt);
    _controller.addListener(_schedulePairingPrompt);
    _schedulePairingPrompt();
  }

  @override
  void dispose() {
    if (_macWindow) MacOsDesktopControls.setHostCloseHandler(null);
    _controller.removeListener(_schedulePairingPrompt);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) {
      final status = _commandError ?? _controller.statusMessage;
      return Scaffold(
        body: _controller.isConnected
            ? RemoteDesktopView(
                key: ObjectKey(_controller),
                controller: _controller,
                status: status,
                onDisconnect: () => unawaited(_run(_controller.disconnect)),
                onFullscreen: () => unawaited(_run(() => _controller.setFullscreen(!_controller.isFullscreen))),
                onStopHosting: _isCommandInProgress ? null : () => unawaited(_run(_controller.stopHosting)),
              )
            : DesktopWorkspace(
                languageMenu: widget.languageMenu,
                controller: _controller,
                status: status?.describe(context.strings),
                onAddDevice: () => unawaited(_openPairing()),
                onSelectDevice: (device) => unawaited(_selectDevice(device)),
                onConfigureDevice: (device) => unawaited(_openPairing(device: device)),
                onForgetDevice: (id, name) => unawaited(_forgetDevice(id, name)),
                onSelectSaved: (device, {required edit}) => unawaited(_selectSaved(device, edit: edit)),
                isBusy: _isCommandInProgress,
                onToggleHosting: _toggleHosting,
                onOpenInvitation: _openHostInvitation,
              ),
      );
    },
  );

  /// Capture the paired ID before discovery can reassign an address.
  Future<void> _forgetDevice(String id, String name) async {
    final owner = _controller;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.strings.forgetDeviceTitle(name)),
        content: Text(context.strings.forgetDeviceMessage),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.strings.cancel)),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.strings.forget),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted && identical(owner, _controller)) {
      await _run(() => owner.forgetDevice(id));
    }
  }

  /// Never tries to connect using an address from a previous network.
  Future<void> _selectSaved(PairedDevice device, {required bool edit}) async {
    final controller = _controller;
    var address = device.wakeAddress;
    if (edit || address == null) {
      address = await showDialog<String>(
        context: context,
        builder: (_) => WakeDeviceDialog(device: device),
      );
    }
    if (!mounted || controller != _controller || address == null) return;
    await _run(() async {
      final monitor = await ViewerDisplay.read(controller.readMonitor);
      if (!mounted || controller != _controller) return;
      final view = View.of(context);
      await controller.connectSavedDevice(
        device.id,
        address!,
        ViewerDisplay.desktop(view, monitor: monitor),
        monitorFps: ViewerDisplay.refreshRate(view, monitor: monitor),
      );
    });
  }

  /// Opens manual pairing or settings for a discovered device.
  Future<void> _openPairing({DiscoveredPeer? device}) {
    if (_commandError != null) setState(() => _commandError = null);
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PairingDialog(controller: _controller, device: device),
    );
  }

  /// Connects trusted hosts directly and opens pairing for unfamiliar hosts.
  Future<void> _selectDevice(DiscoveredPeer device) async {
    if (!_controller.isTrustedDiscovered(device.address)) {
      await _openPairing(device: device);
      return;
    }

    final controller = _controller;
    await _run(() async {
      final monitor = await ViewerDisplay.read(controller.readMonitor);
      if (!mounted || controller != _controller) return;
      final view = View.of(context);
      var needsConfirmation = false;
      await _controller.connectDiscovered(
        device.address,
        desktopSize: ViewerDisplay.desktop(view, monitor: monitor),
        monitorFps: ViewerDisplay.refreshRate(view, monitor: monitor),
        confirm: (_) async {
          needsConfirmation = true;
          return false;
        },
      );
      if (!mounted || _controller.isConnected) return;
      final message = needsConfirmation
          ? const DesktopStatus(DesktopEvent.renewTrust)
          : _controller.statusMessage ?? const DesktopStatus(DesktopEvent.connectFailed);
      setState(() => _commandError = message);
    });
  }

  /// Defers navigation until the current frame has completed.
  void _schedulePairingPrompt() {
    final request = _controller.pairingRequest;
    if (_macWindow && request != _announcedRequest) {
      _announcedRequest = request;
      if (request != null) unawaited(MacOsDesktopControls.announcePairingRequest());
    }
    if (_pairingUpdateScheduled) return;
    _pairingUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pairingUpdateScheduled = false;
      if (mounted) _syncPairingPrompt();
    });
  }

  /// Replaces stale prompts and delivers replies only to their original owner.
  void _syncPairingPrompt() {
    final controller = _controller;
    final request = controller.pairingRequest;
    if (identical(_pairingOwner, controller) && _shownPairingRequest == request) {
      return;
    }

    final previous = _pairingPrompt;
    _pairingPrompt = null;
    _shownPairingRequest = request;
    _pairingOwner = controller;
    if (previous != null && previous.isActive) {
      previous.navigator?.removeRoute(previous);
    }
    if (request == null) return;

    final route = DialogRoute<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PairingApprovalDialog(request: request),
    );
    _pairingPrompt = route;
    unawaited(
      Navigator.of(context, rootNavigator: true).push(route).then((approved) {
        if (!mounted || !identical(_pairingPrompt, route)) return;
        _pairingPrompt = null;
        if (approved != null && identical(_controller, controller) && controller.pairingRequest == request) {
          controller.decidePairing(approved);
        }
      }),
    );
  }

  /// Closing the window is separate from explicitly quitting the application.
  Future<HostCloseAction> _confirmHostClose() async {
    if (!mounted || _controller.hostInvitation == null) return HostCloseAction.cancel;
    final choice = await showDialog<HostCloseAction>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.strings.hostCloseTitle),
        content: Text(context.strings.hostCloseMessage),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, HostCloseAction.cancel), child: Text(context.strings.cancel)),
          TextButton(onPressed: () => Navigator.pop(context, HostCloseAction.quit), child: Text(context.strings.quitApplication)),
          FilledButton(onPressed: () => Navigator.pop(context, HostCloseAction.hide), child: Text(context.strings.keepHosting)),
        ],
      ),
    );
    return choice ?? HostCloseAction.cancel;
  }

  /// Changes incoming availability and presents startup failures.
  void _toggleHosting() {
    if (_controller.hostInvitation != null) {
      unawaited(_run(_controller.stopHosting));
      return;
    }
    unawaited(
      _run(() async {
        await _controller.startHosting();
        if (!mounted || _controller.hostInvitation != null) return;
        if (_controller.statusMessage case final message?) {
          await showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(context.strings.hostingFailed),
              content: Text(message.describe(context.strings)),
              actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.strings.close))],
            ),
          );
        }
      }),
    );
  }

  /// Opens the invitation while a broadcast is active.
  void _openHostInvitation() {
    if (_controller.hostInvitation == null) return;
    unawaited(
      showDialog<void>(
        context: context,
        builder: (_) => HostInvitationDialog(controller: _controller),
      ),
    );
  }

  /// Tracks command completion and displays unexpected failures.
  Future<void> _run(Future<void> Function() command) async {
    if (_isCommandInProgress) return;
    setState(() {
      _isCommandInProgress = true;
      _commandError = null;
    });
    try {
      await command();
    } on Exception catch (error) {
      if (mounted) setState(() => _commandError = DesktopStatus(DesktopEvent.commandFailed, error: error));
    } finally {
      if (mounted) setState(() => _isCommandInProgress = false);
    }
  }
}
