import 'dart:async';

import 'package:flutter/services.dart' show MissingPluginException, PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:stream_core/stream_core.dart';

import '../desktop/desktop_controller.dart';
import '../l10n/strings.dart';
import 'stream_profile_fields.dart';
import 'workspace_panel.dart';

/// Display layouts available during connection setup.
enum _DisplayChoice {
  /// Use the host default.
  automatic(null),

  /// Mirror the primary desktop.
  primary(StreamDisplayMode.primary),

  /// Make the virtual desktop primary without mirroring.
  virtualPrimary(StreamDisplayMode.virtualPrimary),

  /// Create an independent virtual desktop.
  extended(StreamDisplayMode.extended),

  /// Use the current primary screen.
  existing(StreamDisplayMode.existing);

  const _DisplayChoice(this.mode);

  /// Requested host layout, absent for automatic selection.
  final StreamDisplayMode? mode;

  /// Display name of the layout choice.
  String label(BuildContext context) => switch (this) {
    automatic => context.strings.automatic,
    primary => context.strings.primaryDisplay,
    virtualPrimary => context.strings.virtualPrimary,
    extended => context.strings.virtualExtended,
    existing => context.strings.currentPrimary,
  };
}

/// Connection settings and interactive code verification.
class PairingDialog extends StatefulWidget {
  const PairingDialog({required this.controller, required this.device, super.key});

  /// Target of outgoing connection requests.
  final DesktopController controller;

  /// Discovered peer or null for manual entry.
  final DiscoveredPeer? device;

  @override
  State<PairingDialog> createState() => _PairingDialogState();
}

/// Owns draft settings and any pending confirmation.
class _PairingDialogState extends State<PairingDialog> {
  /// Editable invitation code.
  final _invitation = TextEditingController();

  /// Optional address override for another network interface.
  late final _address = TextEditingController(text: widget.device?.address.split(':').first);

  /// Whether the connection starts with an invitation.
  late bool _useInvitation = widget.device == null;

  /// Whether a connection attempt is awaiting completion.
  bool _isConnecting = false;

  /// Code to compare on the host.
  String? _pairingCode;

  /// Decision awaited by the current pairing attempt.
  Completer<bool>? _confirmation;

  /// Failure shown alongside editable settings.
  String? _errorMessage;

  /// Selected remote desktop layout.
  _DisplayChoice _display = _DisplayChoice.automatic;

  /// Whether both peers must use the selected local route.
  bool _lanOnly = false;

  /// Explicit desktop dimensions or null for viewer sizing.
  StreamDesktopSize? _desktopSize;

  /// Whether custom desktop dimensions can be submitted.
  bool _desktopSizeIsValid = true;

  /// Video settings independent of the desktop layout.
  StreamProfileSelection _video = const StreamProfileSelection();

  /// Native mode of the display containing the viewer window.
  ViewerMonitor? _viewerMonitor;

  /// Supported frame rate closest to the monitor refresh rate.
  int? get _monitorFps => switch (_viewerMonitor?.refreshRate) {
    final rate? when rate >= 119 => 120,
    final rate? when rate >= 89 => 90,
    final rate? when rate > 1 => 60,
    _ => null,
  };

  /// Whether the host supplies desktop geometry.
  bool get _usesExistingScreen => _display == _DisplayChoice.existing;

  /// Whether the active resolution fields allow submission.
  bool get _hasValidSizes => (_usesExistingScreen || _desktopSizeIsValid) && _video.isValid;

  /// Whether the selected host has a saved identity.
  bool get _trusted {
    final address = widget.device?.address;
    return address != null && widget.controller.isTrustedDiscovered(address);
  }

  @override
  void initState() {
    super.initState();
    final read = widget.controller.readMonitor;
    if (read != null) unawaited(_readViewerMonitor(read));
  }

  /// Queries native display geometry while retaining Flutter sizing on failure.
  Future<void> _readViewerMonitor(Future<ViewerMonitor?> Function() read) async {
    try {
      final monitor = await read();
      if (mounted && monitor != null) setState(() => _viewerMonitor = monitor);
    } on MissingPluginException {
      // Use Flutter display dimensions when the native query is unavailable.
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
      title: Text(_trusted ? context.strings.connectToComputer : context.strings.pairComputer),
      content: SizedBox(width: 440, child: _buildFields(context)),
      actions: [
        TextButton(
          onPressed: _confirmation != null
              ? _cancelConfirmation
              : _isConnecting
              ? null
              : _close,
          child: Text(context.strings.cancel),
        ),
        if (_confirmation != null)
          FilledButton(onPressed: () => _completeConfirmation(true), child: Text(context.strings.confirm))
        else
          ValueListenableBuilder(
            valueListenable: _invitation,
            builder: (context, value, _) => FilledButton.icon(
              onPressed: _isConnecting || !_hasValidSizes || (_useInvitation && value.text.trim().isEmpty)
                  ? null
                  : () => unawaited(_connect()),
              icon: _isConnecting
                  ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.arrow_forward_rounded, size: 19),
              label: Text(
                _isConnecting
                    ? context.strings.connecting
                    : _useInvitation || _trusted
                    ? context.strings.connect
                    : context.strings.requestAccess,
              ),
            ),
          ),
      ],
    ),
  );

  /// Collects endpoint, display and transport choices.
  Widget _buildFields(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.device case final device?) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: WorkspaceIcon(icon: Icons.computer_outlined, color: theme.colorScheme.primary),
            title: Text(device.name),
            subtitle: Text(device.address),
          ),
          const SizedBox(height: 8),
        ],
        if (_pairingCode case final code?) ...[
          Text(context.strings.enterOnOther),
          const SizedBox(height: 8),
          SelectableText(code, style: theme.textTheme.headlineSmall),
          const SizedBox(height: 8),
          Text(_confirmation == null ? context.strings.waitingApproval : context.strings.confirmPairing),
        ] else if (_useInvitation) ...[
          Text(context.strings.pasteCode),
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
            decoration: InputDecoration(
              labelText: context.strings.connectionCode,
              hintText: 'punk://…',
              prefixIcon: const Icon(Icons.link_rounded, size: 20),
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
            decoration: InputDecoration(
              labelText: context.strings.address,
              prefixIcon: const Icon(Icons.lan_outlined, size: 19),
              helperText: context.strings.addressHint,
            ),
          ),
        ] else if (!_trusted)
          Text(context.strings.pairOnOther),
        const SizedBox(height: 14),
        DropdownButtonFormField<_DisplayChoice>(
          initialValue: _display,
          decoration: InputDecoration(
            labelText: context.strings.hostDisplay,
            helperText: _usesExistingScreen
                ? context.strings.hostDisplayHint
                : _display == _DisplayChoice.virtualPrimary
                ? context.strings.macDisplayHint
                : context.strings.windowsDisplayHint,
            helperMaxLines: 3,
          ),
          isExpanded: true,
          items: [
            for (final option in _DisplayChoice.values)
              DropdownMenuItem(
                value: option,
                child: Text(option.label(context), overflow: TextOverflow.ellipsis),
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
          allowHighFrameRate: widget.controller.readMonitor != null,
          monitorFps: _monitorFps,
          onChanged: (video) => setState(() => _video = video),
        ),
        const SizedBox(height: 14),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(context.strings.lanOnly),
          subtitle: Text(context.strings.lanOnlyHint),
          value: _lanOnly,
          onChanged: _isConnecting ? null : (enabled) => setState(() => _lanOnly = enabled ?? false),
        ),
        if (_errorMessage case final message?) ...[const SizedBox(height: 12), WorkspaceMessage(message: message)],
        if (widget.device != null && !_isConnecting) ...[
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: () => setState(() {
                _useInvitation = !_useInvitation;
                _errorMessage = null;
              }),
              child: Text(_useInvitation ? context.strings.backToRequest : context.strings.useInvitation),
            ),
          ),
        ],
      ],
    );
  }

  /// Starts a single attempt using the current display dimensions.
  Future<void> _connect() async {
    final invitation = _invitation.text.trim();
    if (_isConnecting || !_hasValidSizes || (_useInvitation && invitation.isEmpty)) {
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
      _showError(widget.controller.statusMessage?.describe(context.strings) ?? context.strings.connectFailed);
    } on FormatException {
      if (mounted) _showError(context.strings.invalidInvitation);
    } on Exception {
      if (mounted) _showError(context.strings.connectFailed);
    }
  }

  /// Resolves physical pixel dimensions within the desktop budget.
  StreamDesktopSize _viewerDesktopSize() {
    final pixels = View.of(context).display.size;
    final monitor = _viewerMonitor;
    return StreamGeometry.viewerDesktop(
      width: monitor?.width.toDouble() ?? pixels.width,
      height: monitor?.height.toDouble() ?? pixels.height,
    );
  }

  /// Displays a code and waits for the viewer's decision.
  Future<bool> _confirmPairing(String code) async {
    if (!mounted || !_isConnecting || _confirmation != null) return false;
    final confirmation = Completer<bool>();
    setState(() {
      _pairingCode = code;
      _confirmation = confirmation;
    });
    return confirmation.future;
  }

  /// Resolves the pending code comparison once.
  void _completeConfirmation(bool approved) {
    final confirmation = _confirmation;
    if (confirmation == null) return;
    setState(() => _confirmation = null);
    confirmation.complete(approved);
  }

  /// Rejects pending approval and dismisses the dialog.
  void _cancelConfirmation() {
    _completeConfirmation(false);
    _close();
  }

  /// Dismisses this route without popping another dialog above it.
  void _close() {
    final route = ModalRoute.of(context);
    if (route?.isCurrent ?? false) {
      Navigator.of(context).pop();
    } else if (route != null && route.isActive) {
      route.navigator?.removeRoute(route);
    }
  }

  /// Replaces only the host portion of a complete invitation.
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

  /// Ends confirmation and restores editing after a failed attempt.
  void _showError(String message) {
    _completeConfirmation(false);
    setState(() {
      _isConnecting = false;
      _pairingCode = null;
      _errorMessage = message;
    });
  }
}
