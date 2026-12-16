import 'package:material_ui/material_ui.dart';
import 'package:stream_lan/stream_lan.dart';

import '../desktop/paired_device.dart';
import '../l10n/strings.dart';

/// Collects the adapter address once for a paired computer.
class WakeDeviceDialog extends StatefulWidget {
  const WakeDeviceDialog({required this.device, super.key});

  /// The offline computer selected by the user.
  final PairedDevice device;

  @override
  State<WakeDeviceDialog> createState() => _WakeDeviceDialogState();
}

class _WakeDeviceDialogState extends State<WakeDeviceDialog> {
  final _form = GlobalKey<FormState>();
  late String _address = widget.device.wakeAddress ?? '';

  void _submit() {
    if (_form.currentState!.validate()) Navigator.of(context).pop(_address);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.device.name),
    content: SizedBox(
      width: 380,
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(context.strings.wakeHelp),
            const SizedBox(height: 18),
            TextFormField(
              initialValue: _address,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(labelText: context.strings.wakeAddress, hintText: 'A0:B1:C2:D3:E4:F5'),
              onChanged: (value) => _address = value,
              validator: (value) => WakeOnLan.parse(value ?? '') == null ? context.strings.wakeInvalid : null,
              onFieldSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.strings.cancel)),
      FilledButton.icon(onPressed: _submit, icon: const Icon(Icons.arrow_forward_rounded), label: Text(context.strings.connect)),
    ],
  );
}
