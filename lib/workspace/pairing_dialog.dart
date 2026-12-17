import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:stream_core/stream_core.dart';

import '../desktop/desktop_controller.dart';
import '../desktop/viewer_display.dart';
import '../l10n/strings.dart';
import 'device_platform_icon.dart';
import 'stream_profile_fields.dart';
import 'workspace_panel.dart';

/// Connection settings and pending host approval.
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
  final _address = TextEditingController();

  /// Whether a connection attempt is awaiting completion.
  bool _isConnecting = false;

  /// Only older hosts require a code. New hosts prompt immediately.
  String? _approval;
  Completer<void>? _cancellation;

  /// Failure shown alongside editable settings.
  String? _errorMessage;

  /// Explicit desktop dimensions or null for viewer sizing.
  StreamDesktopSize? _desktopSize;

  /// Whether custom desktop dimensions can be submitted.
  bool _desktopSizeIsValid = true;

  /// Video settings independent of the desktop layout.
  StreamProfileSelection _video = const StreamProfileSelection();

  /// Native mode of the display containing the viewer window.
  ViewerMonitor? _viewerMonitor;

  /// Resolve the exact refresh rate independently of the chosen resolution.
  int get _monitorFps => ViewerDisplay.refreshRate(View.of(context), monitor: _viewerMonitor);

  /// Whether the active resolution fields allow submission.
  bool get _hasValidSizes => _desktopSizeIsValid && _video.isValid;

  /// Only manual connections require an invitation.
  bool get _useInvitation => widget.device == null;

  /// Whether the selected host has a saved identity.
  bool get _trusted {
    final address = widget.device?.address;
    return address != null && widget.controller.isTrustedDiscovered(address);
  }

  @override
  void initState() {
    super.initState();
    unawaited(_refreshViewerMonitor());
  }

  /// Queries native display geometry while retaining Flutter sizing on failure.
  Future<void> _refreshViewerMonitor() async {
    final connecting = _isConnecting;
    final monitor = await ViewerDisplay.read(widget.controller.readMonitor);
    if (!mounted || connecting != _isConnecting || _viewerMonitor == monitor) return;
    setState(() => _viewerMonitor = monitor);
  }

  @override
  void dispose() {
    _cancelPending();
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
          onPressed: _approval != null
              ? () {
                  _cancelPending();
                  _close();
                }
              : _isConnecting
              ? null
              : _close,
          child: Text(context.strings.cancel),
        ),
        if (_approval == null)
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
    if (_approval case final legacyCode?) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox.square(dimension: 32, child: CircularProgressIndicator(strokeWidth: 3)),
          const SizedBox(height: 18),
          Text(context.strings.waitingApproval, textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
          if (widget.device case final device?) ...[const SizedBox(height: 6), Text(device.name)],
          if (legacyCode.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(context.strings.enterOnOther),
            SelectableText(legacyCode, style: theme.textTheme.headlineSmall),
          ],
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.device case final device?) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: DevicePlatformIcon(widget.controller.platformFor(device.address)),
            title: Text(device.name),
            subtitle: Text(device.address),
          ),
          const SizedBox(height: 8),
        ],
        if (_useInvitation) ...[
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
        StreamDesktopSizeFields(
          key: const ValueKey('connectionDesktopSizeFields'),
          viewerSize: _viewerDesktopSize(),
          enabled: !_isConnecting,
          onChanged: (size, isValid) => setState(() {
            _desktopSize = size;
            _desktopSizeIsValid = isValid;
          }),
        ),
        const SizedBox(height: 14),
        StreamProfileFields(
          key: const ValueKey('connectionStreamProfile'),
          desktopSize: _desktopSizeIsValid ? _desktopSize : null,
          enabled: !_isConnecting,
          allowHighFrameRate: true,
          monitorFps: _monitorFps,
          onChanged: (video) => setState(() => _video = video),
        ),
        if (_errorMessage case final message?) ...[const SizedBox(height: 12), WorkspaceMessage(message: message)],
      ],
    );
  }

  /// Starts a single attempt using the current display dimensions.
  Future<void> _connect() async {
    final invitation = _invitation.text.trim();
    if (_isConnecting || !_hasValidSizes || (_useInvitation && invitation.isEmpty)) {
      return;
    }
    final cancellation = _cancellation = Completer<void>();
    setState(() {
      _isConnecting = true;
      _errorMessage = null;
    });
    try {
      // The window can move to another monitor while the dialog is open.
      if (_desktopSize == null || _video.fps == null) await _refreshViewerMonitor();
      if (!mounted) return;
      final desktopSize = _desktopSize ?? _viewerDesktopSize();
      final profile = _video.resolve(desktopSize, monitorFps: _monitorFps);
      if (_useInvitation) {
        await widget.controller.connect(
          _applyAddress(invitation),
          profile: profile,
          monitorFps: _monitorFps,
          desktopSize: desktopSize,
          confirm: _requestApproval,
          cancelPairing: cancellation.future,
        );
      } else {
        await widget.controller.connectDiscovered(
          widget.device!.address,
          profile: profile,
          monitorFps: _monitorFps,
          desktopSize: desktopSize,
          confirm: _requestApproval,
          cancelPairing: cancellation.future,
        );
      }
      if (!mounted || _cancellation != cancellation) return;
      _cancellation = null;
      final status = widget.controller.statusMessage;
      if (widget.controller.isConnected || status?.isApprovalTimeout == true) {
        _close();
        return;
      }
      _showError(status?.describe(context.strings) ?? context.strings.connectFailed);
    } on FormatException {
      if (mounted) _showError(context.strings.invalidInvitation);
    } on Exception {
      if (mounted) _showError(context.strings.connectFailed);
    }
  }

  /// Resolves physical pixel dimensions within the desktop budget.
  StreamDesktopSize _viewerDesktopSize() => ViewerDisplay.desktop(View.of(context), monitor: _viewerMonitor);

  /// The request button is the viewer's consent. No second confirmation.
  Future<bool> _requestApproval(String legacyCode) async {
    if (!mounted || !_isConnecting || _cancellation == null) return false;
    setState(() => _approval = legacyCode);
    return true;
  }

  void _cancelPending() {
    _cancellation?.complete();
    _cancellation = null;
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
    _cancellation = null;
    setState(() {
      _isConnecting = false;
      _approval = null;
      _errorMessage = message;
    });
  }
}
