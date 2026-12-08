import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'desktop_controller.dart';
import 'desktop_workspace.dart';
import 'host_invitation_dialog.dart';
import 'hosting_panel.dart' show StreamQuality;
import 'pairing_dialog.dart';
import 'remote_desktop_view.dart';

class DesktopPage extends StatefulWidget {
  const DesktopPage({required this.controller, super.key});

  final DesktopController controller;

  @override
  State<DesktopPage> createState() => _DesktopPageState();
}

class _DesktopPageState extends State<DesktopPage> {
  StreamQuality _quality = StreamQuality.balanced;
  String? _commandError;
  bool _isCommandInProgress = false;

  DesktopController get _controller => widget.controller;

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
                onFullscreen: () => unawaited(
                  _run(
                    () => _controller.setFullscreen(!_controller.isFullscreen),
                  ),
                ),
                onStopHosting: _isCommandInProgress
                    ? null
                    : () => unawaited(_run(_controller.stopHosting)),
              )
            : DesktopWorkspace(
                controller: _controller,
                status: status,
                onAddDevice: () => unawaited(_openPairing()),
                onSelectDevice: (device) =>
                    unawaited(_openPairing(device: device)),
                quality: _quality,
                onSelectQuality: _selectQuality,
                isBusy: _isCommandInProgress || _controller.isConnecting,
                onToggleHosting: _toggleHosting,
                onOpenInvitation: _openHostInvitation,
              ),
      );
    },
  );

  void _selectQuality(StreamQuality quality) =>
      setState(() => _quality = quality);

  Future<void> _openPairing({({String name, String address})? device}) =>
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => PairingDialog(controller: _controller, device: device),
      );

  void _toggleHosting() {
    if (_controller.hostInvitation != null) {
      unawaited(_run(_controller.stopHosting));
      return;
    }
    unawaited(
      _run(() async {
        await _controller.startHosting(
          width: _quality.width,
          height: _quality.height,
          fps: _quality.fps,
        );
        if (mounted) _openHostInvitation();
      }),
    );
  }

  void _openHostInvitation() {
    if (_controller.hostInvitation == null) return;
    unawaited(
      showDialog<void>(
        context: context,
        builder: (_) => HostInvitationDialog(controller: _controller),
      ),
    );
  }

  Future<void> _run(Future<void> Function() command) async {
    if (_isCommandInProgress) return;
    setState(() {
      _isCommandInProgress = true;
      _commandError = null;
    });
    try {
      await command();
    } on Exception catch (error) {
      if (mounted) setState(() => _commandError = error.toString());
    } finally {
      if (mounted) setState(() => _isCommandInProgress = false);
    }
  }
}
