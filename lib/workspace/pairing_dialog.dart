import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:punk_windows/punk_windows.dart';
import 'package:stream_core/stream_core.dart';

import 'desktop_controller.dart';
import 'stream_profile_fields.dart';
import 'workspace_panel.dart';

enum _DisplayChoice {
  automatic('Авто', null),
  primary('Основной дисплей', StreamDisplayMode.primary),
  virtualPrimary(
    'Основной виртуальный без зеркала',
    StreamDisplayMode.virtualPrimary,
  ),
  extended('Отдельный виртуальный дисплей', StreamDisplayMode.extended),
  existing('Текущий основной экран', StreamDisplayMode.existing);

  const _DisplayChoice(this.label, this.mode);

  final String label;
  final StreamDisplayMode? mode;
}

class PairingDialog extends StatefulWidget {
  const PairingDialog({
    required this.controller,
    required this.device,
    super.key,
  });

  final DesktopController controller;
  final ({String name, String address})? device;

  @override
  State<PairingDialog> createState() => _PairingDialogState();
}

class _PairingDialogState extends State<PairingDialog> {
  final _invitation = TextEditingController();
  late final _address = TextEditingController(
    text: widget.device?.address.split(':').first,
  );
  late bool _useInvitation = widget.device == null;
  bool _isConnecting = false;
  String? _pairingCode;
  Completer<bool>? _confirmation;
  String? _errorMessage;
  _DisplayChoice _display = _DisplayChoice.automatic;
  bool _lanOnly = false;
  StreamDesktopSize? _desktopSize;
  bool _desktopSizeIsValid = true;
  StreamProfileSelection _video = const StreamProfileSelection();
  ({int width, int height, int refreshRate})? _viewerMonitor;

  bool get _windowsViewer => defaultTargetPlatform == TargetPlatform.windows;

  int? get _monitorFps => switch (_viewerMonitor?.refreshRate) {
    final rate? when rate >= 119 => 120,
    final rate? when rate >= 89 => 90,
    final rate? when rate > 1 => 60,
    _ => null,
  };

  bool get _usesExistingScreen => _display == _DisplayChoice.existing;

  bool get _hasValidSizes =>
      (_usesExistingScreen || _desktopSizeIsValid) && _video.isValid;

  bool get _trusted {
    final address = widget.device?.address;
    return address != null && widget.controller.isTrustedDiscovered(address);
  }

  @override
  void initState() {
    super.initState();
    if (_windowsViewer) unawaited(_readViewerMonitor());
  }

  Future<void> _readViewerMonitor() async {
    try {
      final monitor = await const WindowsDesktopControls().viewerDisplay();
      if (mounted && monitor != null) setState(() => _viewerMonitor = monitor);
    } on MissingPluginException {
      // Older Windows plugin builds can still use the Flutter display.
    } on PlatformException {
      // The window's monitor can disappear while opening the dialog.
    }
  }

  @override
  void dispose() {
    _confirmation?.complete(false);
    _invitation.dispose();
    _address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_isConnecting,
    child: AlertDialog(
      scrollable: true,
      title: Text(_trusted ? 'Подключение к ПК' : 'Сопряжение с ПК'),
      content: SizedBox(width: 440, child: _buildFields(context)),
      actions: [
        TextButton(
          onPressed: _confirmation != null
              ? _cancelConfirmation
              : _isConnecting
              ? null
              : _close,
          child: const Text('Отмена'),
        ),
        if (_confirmation != null)
          FilledButton(
            onPressed: () => _completeConfirmation(true),
            child: const Text('Подтвердить'),
          )
        else
          ValueListenableBuilder(
            valueListenable: _invitation,
            builder: (context, value, _) => FilledButton.icon(
              onPressed:
                  _isConnecting ||
                      !_hasValidSizes ||
                      (_useInvitation && value.text.trim().isEmpty)
                  ? null
                  : () => unawaited(_connect()),
              icon: _isConnecting
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.arrow_forward_rounded, size: 19),
              label: Text(
                _isConnecting
                    ? 'Подключение…'
                    : _useInvitation || _trusted
                    ? 'Подключиться'
                    : 'Запросить доступ',
              ),
            ),
          ),
      ],
    ),
  );

  Widget _buildFields(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.device case final device?) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: WorkspaceIcon(
              icon: Icons.computer_outlined,
              color: theme.colorScheme.primary,
            ),
            title: Text(device.name),
            subtitle: Text(device.address),
          ),
          const SizedBox(height: 8),
        ],
        if (_pairingCode case final code?) ...[
          const Text('Введите этот код на другом ПК.'),
          const SizedBox(height: 8),
          SelectableText(code, style: theme.textTheme.headlineSmall),
          const SizedBox(height: 8),
          Text(
            _confirmation == null
                ? 'Ожидание подтверждения на другом ПК.'
                : 'Подтвердите сопряжение на этом ПК.',
          ),
        ] else if (_useInvitation) ...[
          const Text(
            'Вставьте одноразовый код с компьютера, на котором включён приём.',
          ),
          const SizedBox(height: 17),
          TextField(
            controller: _invitation,
            enabled: !_isConnecting,
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            minLines: 1,
            maxLines: 3,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => unawaited(_connect()),
            decoration: const InputDecoration(
              labelText: 'Код подключения',
              hintText: 'punk://…',
              prefixIcon: Icon(Icons.link_rounded, size: 20),
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _address,
            enabled: !_isConnecting,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => unawaited(_connect()),
            decoration: const InputDecoration(
              labelText: 'IPv4-адрес (необязательно)',
              prefixIcon: Icon(Icons.lan_outlined, size: 19),
              helperText: 'Адрес из кода используется, если поле пустое.',
            ),
          ),
        ] else if (!_trusted)
          const Text('На другом ПК нужно ввести код сопряжения.'),
        const SizedBox(height: 14),
        DropdownButtonFormField<_DisplayChoice>(
          initialValue: _display,
          decoration: InputDecoration(
            labelText: 'Дисплей хоста',
            helperText: _usesExistingScreen
                ? 'Режим экрана задаётся в настройках хоста.'
                : _display == _DisplayChoice.virtualPrimary
                ? 'На время сеанса виртуальный экран становится основным на Mac. '
                      'Подключённые мониторы остаются отдельными экранами.'
                : 'Windows-хост передаёт основной экран. Отдельный виртуальный '
                      'дисплей доступен на macOS.',
            helperMaxLines: 3,
          ),
          isExpanded: true,
          items: [
            for (final option in _DisplayChoice.values)
              DropdownMenuItem(
                value: option,
                child: Text(option.label, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: _isConnecting
              ? null
              : (option) {
                  if (option != null) setState(() => _display = option);
                },
        ),
        Visibility(
          visible: !_usesExistingScreen,
          maintainState: true,
          child: Padding(
            padding: const EdgeInsets.only(top: 14),
            child: StreamDesktopSizeFields(
              key: const ValueKey('connectionDesktopSizeFields'),
              viewerSize: _viewerDesktopSize(),
              enabled: !_isConnecting && !_usesExistingScreen,
              onChanged: (size, isValid) => setState(() {
                _desktopSize = size;
                _desktopSizeIsValid = isValid;
              }),
            ),
          ),
        ),
        const SizedBox(height: 14),
        StreamProfileFields(
          key: const ValueKey('connectionStreamProfile'),
          desktopSize: _usesExistingScreen
              ? _viewerDesktopSize()
              : _desktopSizeIsValid
              ? _desktopSize
              : null,
          enabled: !_isConnecting,
          allowHighFrameRate: _windowsViewer,
          monitorFps: _monitorFps,
          onChanged: (video) => setState(() => _video = video),
        ),
        const SizedBox(height: 14),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Только локальный маршрут'),
          subtitle: const Text(
            'Исключает VPN-адреса при выборе маршрута WebRTC.',
          ),
          value: _lanOnly,
          onChanged: _isConnecting
              ? null
              : (enabled) => setState(() => _lanOnly = enabled ?? false),
        ),
        if (_errorMessage case final message?) ...[
          const SizedBox(height: 12),
          WorkspaceMessage(message: message),
        ],
        if (widget.device != null && !_isConnecting) ...[
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: () => setState(() {
                _useInvitation = !_useInvitation;
                _errorMessage = null;
              }),
              child: Text(
                _useInvitation
                    ? 'Вернуться к запросу доступа'
                    : 'Подключиться по приглашению',
              ),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _connect() async {
    final invitation = _invitation.text.trim();
    if (_isConnecting ||
        !_hasValidSizes ||
        (_useInvitation && invitation.isEmpty)) {
      return;
    }
    final viewerSize = _viewerDesktopSize();
    final desktopSize = _usesExistingScreen ? null : _desktopSize ?? viewerSize;
    final profile = _video.resolve(desktopSize ?? viewerSize);
    setState(() {
      _isConnecting = true;
      _errorMessage = null;
    });
    try {
      if (_useInvitation) {
        await widget.controller.connect(
          _applyAddress(invitation),
          profile: profile,
          desktopSize: desktopSize,
          displayMode: _display.mode,
          lanOnly: _lanOnly,
          confirm: _confirmPairing,
        );
      } else {
        await widget.controller.connectDiscovered(
          widget.device!.address,
          profile: profile,
          desktopSize: desktopSize,
          displayMode: _display.mode,
          lanOnly: _lanOnly,
          confirm: _confirmPairing,
        );
      }
      if (!mounted) return;
      if (widget.controller.isConnected) {
        _close();
        return;
      }
      _showError(widget.controller.statusMessage ?? 'Не удалось подключиться');
    } on FormatException catch (error) {
      if (mounted) _showError(error.message);
    } on Exception catch (error) {
      if (mounted) _showError(error.toString());
    }
  }

  StreamDesktopSize _viewerDesktopSize() {
    final pixels = View.of(context).display.size;
    final monitor = _viewerMonitor;
    final profile = viewerStreamProfile(
      width: monitor?.width.toDouble() ?? pixels.width,
      height: monitor?.height.toDouble() ?? pixels.height,
    );
    return (width: profile.width, height: profile.height);
  }

  Future<bool> _confirmPairing(String code) async {
    if (!mounted || !_isConnecting || _confirmation != null) return false;
    final confirmation = Completer<bool>();
    setState(() {
      _pairingCode = code;
      _confirmation = confirmation;
    });
    return confirmation.future;
  }

  void _completeConfirmation(bool approved) {
    final confirmation = _confirmation;
    if (confirmation == null) return;
    setState(() => _confirmation = null);
    confirmation.complete(approved);
  }

  void _cancelConfirmation() {
    _completeConfirmation(false);
    _close();
  }

  void _close() {
    final route = ModalRoute.of(context);
    if (route?.isCurrent ?? false) {
      Navigator.of(context).pop();
    } else if (route != null && route.isActive) {
      route.navigator?.removeRoute(route);
    }
  }

  String _applyAddress(String invitation) {
    final address = _address.text.trim();
    if (address.isEmpty) return invitation;
    final uri = Uri.tryParse(invitation);
    if (uri == null ||
        uri.scheme != 'punk' ||
        !uri.hasPort ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.path.isNotEmpty ||
        uri.hasQuery ||
        uri.fragment.isEmpty) {
      return invitation;
    }
    return uri.replace(host: address).toString();
  }

  void _showError(String message) {
    _completeConfirmation(false);
    setState(() {
      _isConnecting = false;
      _pairingCode = null;
      _errorMessage = message;
    });
  }
}
