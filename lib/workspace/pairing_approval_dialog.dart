import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stream_core/stream_core.dart';

import '../l10n/strings.dart';

/// Asks the host to match a code before approving a viewer.
class PairingApprovalDialog extends StatefulWidget {
  const PairingApprovalDialog({required this.request, super.key});

  /// Viewer name and expected verification code.
  final PairingRequest request;

  @override
  State<PairingApprovalDialog> createState() => _PairingApprovalDialogState();
}

/// Holds the host's entry only while this prompt is open.
class _PairingApprovalDialogState extends State<PairingApprovalDialog> {
  /// Digits entered by the host.
  String _code = '';

  @override
  Widget build(BuildContext context) {
    final request = widget.request;
    final matches = _code == request.code;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(context.strings.connectionRequest),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.strings.requestAccessFrom(request.name)),
            const SizedBox(height: 12),
            Text(context.strings.enterCode),
            const SizedBox(height: 8),
            TextField(
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.go,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
              onChanged: (value) => setState(() => _code = value),
              onSubmitted: (value) {
                if (value == request.code) {
                  Navigator.of(context).pop(true);
                }
              },
              decoration: InputDecoration(
                labelText: context.strings.pairingCode,
                errorText: _code.length == 6 && !matches ? context.strings.codeMismatch : null,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(context.strings.deny)),
          FilledButton(onPressed: matches ? () => Navigator.of(context).pop(true) : null, child: Text(context.strings.allow)),
        ],
      ),
    );
  }
}
