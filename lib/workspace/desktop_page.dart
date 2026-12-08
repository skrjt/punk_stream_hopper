import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../desktop/host_display.dart';
import 'desktop_controller.dart';
import 'desktop_workspace.dart';
import 'host_invitation_dialog.dart';
import 'pairing_dialog.dart';
import 'remote_desktop_view.dart';

class DesktopPage extends StatefulWidget {
  const DesktopPage({required this.controller, super.key});

  final DesktopController controller;

  @override
  State<DesktopPage> createState() => _DesktopPageState();
}

class _DesktopPageState extends State<DesktopPage> {
  HostDisplay? _display;
  String? _commandError;
  bool _isCommandInProgress = false;
  DialogRoute<bool>? _pairingPrompt;
  ({String name, String code})? _shownPairingRequest;
  DesktopController? _pairingOwner;
  bool _pairingUpdateScheduled = false;

  DesktopController get _controller => widget.controller;

  HostDisplay get _hostDisplay => _controller.supportsVirtualDisplays
      ? _display ?? _controller.preferredHostDisplay
      : HostDisplay.primary;

  @override
  void initState() {
    super.initState();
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
                onSelectDevice: (device) => unawaited(_selectDevice(device)),
                display: _hostDisplay,
                onSelectDisplay: (display) =>
                    setState(() => _display = display),
                isBusy: _isCommandInProgress,
                onToggleHosting: _toggleHosting,
                onOpenInvitation: _openHostInvitation,
              ),
      );
    },
  );

  Future<void> _openPairing({({String name, String address})? device}) =>
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => PairingDialog(controller: _controller, device: device),
      );

  Future<void> _selectDevice(({String name, String address}) device) async {
    if (!_controller.isTrustedDiscovered(device.address)) {
      await _openPairing(device: device);
      return;
    }

    await _run(() async {
      var needsConfirmation = false;
      await _controller.connectDiscovered(
        device.address,
        confirm: (_) async {
          needsConfirmation = true;
          return false;
        },
      );
      if (!mounted || _controller.isConnected) return;
      final message = needsConfirmation
          ? 'Доверие к этому ПК нужно подтвердить заново.'
          : _controller.statusMessage ?? 'Не удалось подключиться';
      setState(() => _commandError = message);
    });
  }

  void _schedulePairingPrompt() {
    if (_pairingUpdateScheduled) return;
    _pairingUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pairingUpdateScheduled = false;
      if (mounted) _syncPairingPrompt();
    });
  }

  void _syncPairingPrompt() {
    final controller = _controller;
    final request = controller.pairingRequest;
    if (identical(_pairingOwner, controller) &&
        _shownPairingRequest == request) {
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

    var code = '';
    final route = DialogRoute<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final matches = code == request.code;
          return PopScope(
            canPop: false,
            child: AlertDialog(
              title: const Text('Запрос на подключение'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${request.name} запрашивает доступ к этому ПК.'),
                  const SizedBox(height: 12),
                  const Text('Введите код, показанный на другом ПК.'),
                  const SizedBox(height: 8),
                  TextField(
                    autofocus: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.go,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(6),
                    ],
                    onChanged: (value) => update(() => code = value),
                    onSubmitted: (value) {
                      if (value == request.code) {
                        Navigator.of(context).pop(true);
                      }
                    },
                    decoration: InputDecoration(
                      labelText: 'Код сопряжения',
                      errorText: code.length == 6 && !matches
                          ? 'Код не совпадает'
                          : null,
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text('Отклонить'),
                ),
                FilledButton(
                  onPressed: matches
                      ? () => Navigator.of(context).pop(true)
                      : null,
                  child: const Text('Разрешить'),
                ),
              ],
            ),
          );
        },
      ),
    );
    _pairingPrompt = route;
    unawaited(
      Navigator.of(context, rootNavigator: true).push(route).then((approved) {
        if (!mounted || !identical(_pairingPrompt, route)) return;
        _pairingPrompt = null;
        if (approved != null &&
            identical(_controller, controller) &&
            controller.pairingRequest == request) {
          controller.decidePairing(approved);
        }
      }),
    );
  }

  void _toggleHosting() {
    if (_controller.hostInvitation != null) {
      unawaited(_run(_controller.stopHosting));
      return;
    }
    unawaited(
      _run(() async {
        await _controller.startHosting(display: _hostDisplay);
        if (!mounted || _controller.hostInvitation != null) return;
        if (_controller.statusMessage case final message?) {
          await showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Не удалось включить приём'),
              content: Text(message),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Закрыть'),
                ),
              ],
            ),
          );
        }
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
