import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'desktop_controller.dart';
import 'workspace_panel.dart';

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
  bool _isConnecting = false;
  String? _errorMessage;

  @override
  void dispose() {
    _invitation.dispose();
    _address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_isConnecting,
    child: AlertDialog(
      scrollable: true,
      title: const Text('Сопряжение с ПК'),
      content: SizedBox(width: 440, child: _buildFields(context)),
      actions: [
        TextButton(
          onPressed: _isConnecting ? null : () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        ValueListenableBuilder(
          valueListenable: _invitation,
          builder: (context, value, _) => FilledButton.icon(
            onPressed: _isConnecting || value.text.trim().isEmpty
                ? null
                : () => unawaited(_connect()),
            icon: _isConnecting
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.arrow_forward_rounded, size: 19),
            label: Text(_isConnecting ? 'Подключение…' : 'Подключиться'),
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
        if (_errorMessage case final message?) ...[
          const SizedBox(height: 12),
          WorkspaceMessage(message: message),
        ],
      ],
    );
  }

  Future<void> _connect() async {
    final invitation = _invitation.text.trim();
    if (_isConnecting || invitation.isEmpty) return;
    setState(() {
      _isConnecting = true;
      _errorMessage = null;
    });
    try {
      await widget.controller.connect(_applyAddress(invitation));
      if (!mounted) return;
      if (widget.controller.isConnected) {
        Navigator.of(context).pop();
        return;
      }
      _showError(widget.controller.statusMessage ?? 'Не удалось подключиться');
    } on FormatException catch (error) {
      if (mounted) _showError(error.message);
    } on Exception catch (error) {
      if (mounted) _showError(error.toString());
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

  void _showError(String message) => setState(() {
    _isConnecting = false;
    _errorMessage = message;
  });
}
