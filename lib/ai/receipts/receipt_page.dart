import 'package:material_ui/material_ui.dart';

import '../../domain/budget.dart';
import '../../domain/budget_controller.dart';
import '../../savings/savings_import.dart' show parseImportAmount;
import '../../ui_kit/format.dart';
import '../ai_entitlement.dart';
import 'receipt_extractor.dart';
import 'receipt_session.dart';

/// RN `BudgetReceiptScanScreen` over the local layer: pick -> extract ->
/// review/edit -> confirm. Back and Cancel write nothing; only
/// "Add items" reaches `editBatch`. Not mounted in app navigation (the
/// integrator wires its entry and a production extractor); the journey pushes
/// it with the fake extractor.
class ReceiptDraftPage extends StatefulWidget {
  const ReceiptDraftPage({
    required this.controller,
    required this.extractor,
    required this.picker,
    required this.gate,
    super.key,
  });
  final BudgetController controller;
  final ReceiptExtractor extractor;
  final ReceiptImagePicker picker;
  final AiGateDecision Function() gate;

  @override
  State<ReceiptDraftPage> createState() => _ReceiptDraftPageState();
}

class _ReceiptDraftPageState extends State<ReceiptDraftPage> {
  late final ReceiptDraftSession _session;
  String? _message;
  bool _confirming = false;
  final _controllers = <String, TextEditingController>{};

  @override
  void initState() {
    super.initState();
    _session = ReceiptDraftSession(
      controller: widget.controller,
      extractor: widget.extractor,
      gate: widget.gate,
    )..addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _session.removeListener(_changed);
    _session.cancel();
    _session.dispose();
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _text(String key, String initial) =>
      _controllers.putIfAbsent(key, () => TextEditingController(text: initial));

  // RN BudgetReceiptScanScreen.tsx formatMoney wrapper: grouped symbol, 2
  // decimals, for the tax/saved/total displays.
  String _display(int minor) => formatMinor(
    minor,
    widget.controller.view.currency,
    decimals: 2,
  );

  // RN centsToDollars: a plain decimal for the editable price field, no
  // currency code or grouping — that's what the user types back.
  String _decimal(int minor) =>
      Money(minor, currency: widget.controller.view.currency).toDecimalString();

  Future<void> _scan(ReceiptSource source) async {
    final image = await widget.picker.pick(source);
    if (image == null) return;
    for (final c in _controllers.values) {
      c.dispose();
    }
    _controllers.clear();
    await _session.scan(image);
  }

  Future<void> _confirm() async {
    // A double tap shares one confirm; only the first may close the page.
    if (_confirming) return;
    _confirming = true;
    try {
      final r = await _session.confirm();
      if (!mounted) return;
      _message = 'Added ${r.written} item${r.written == 1 ? '' : 's'}';
      Navigator.of(context).pop(r);
    } catch (e) {
      _confirming = false;
      if (mounted) setState(() => _message = 'Could not add items: $e');
    }
  }

  void _cancel() {
    _session.cancel();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final d = _session.draft;
    final s = _session.state;
    final exponent = Money.exponents[widget.controller.view.currency] ?? 2;
    return PopScope(
      onPopInvokedWithResult: (_, _) => _session.cancel(),
      child: Scaffold(
        appBar: AppBar(title: const Text('Scan receipt')),
        body: ListView(
          key: const ValueKey('receipt-list'),
          padding: const EdgeInsets.all(16),
          children: [
            if (s == ReceiptSessionState.idle ||
                s == ReceiptSessionState.denied ||
                s == ReceiptSessionState.failed ||
                s == ReceiptSessionState.cancelled) ...[
              const Text(
                'Photograph or pick a receipt. Nothing is saved until you '
                'confirm.',
              ),
              FilledButton(
                key: const ValueKey('receipt-scan-library'),
                onPressed: () => _scan(ReceiptSource.library),
                child: const Text('Choose receipt'),
              ),
            ],
            if (s == ReceiptSessionState.extracting)
              const Center(child: CircularProgressIndicator()),
            if (s == ReceiptSessionState.denied)
              Text(
                'AI is not available for receipts (${_session.denial?.name}).',
                key: const ValueKey('receipt-denied'),
              ),
            if (s == ReceiptSessionState.failed)
              const Text(
                'Could not read this receipt. Nothing was saved.',
                key: ValueKey('receipt-error'),
              ),
            if (d != null && s != ReceiptSessionState.confirmed) ...[
              const Text('Review each item before adding.'),
              TextField(
                key: const ValueKey('field-vendor'),
                controller: _text('vendor', d.vendor),
                decoration: const InputDecoration(labelText: 'Store'),
                onChanged: _session.setVendor,
              ),
              Text(
                'Date ${d.purchaseDate}',
                key: const ValueKey('receipt-date'),
              ),
              for (final (i, item) in d.items.indexed) ...[
                CheckboxListTile(
                  key: ValueKey('receipt-item-$i'),
                  value: item.include,
                  onChanged: (v) => _session.updateItem(i, include: v ?? false),
                  title: TextField(
                    key: ValueKey('field-item-name-$i'),
                    controller: _text('name$i', item.name),
                    onChanged: (v) => _session.updateItem(i, name: v),
                  ),
                  subtitle: Text(
                    '${item.categoryName ?? 'No category'}'
                    '${item.tax > 0 ? ' · tax ${_display(item.tax)}' : ''}'
                    '${item.saved > 0 ? ' · saved ${_display(item.saved)}' : ''}',
                  ),
                ),
                TextField(
                  key: ValueKey('field-item-amount-$i'),
                  controller: _text('amount$i', _decimal(item.amount)),
                  decoration: const InputDecoration(labelText: 'Price'),
                  keyboardType: TextInputType.number,
                  onChanged: (v) {
                    final minor = parseImportAmount(v, exponent: exponent);
                    if (minor != null) _session.updateItem(i, amount: minor);
                  },
                ),
              ],
              Text(
                _display(d.included.fold(0, (a, i) => a + i.amount)),
                key: const ValueKey('receipt-total'),
              ),
              if (_message != null)
                Text(_message!, key: const ValueKey('receipt-message')),
              Row(
                children: [
                  TextButton(
                    key: const ValueKey('receipt-cancel'),
                    onPressed: _cancel,
                    child: const Text('Cancel'),
                  ),
                  const Spacer(),
                  FilledButton(
                    key: const ValueKey('receipt-confirm'),
                    onPressed: s == ReceiptSessionState.review
                        ? _confirm
                        : null,
                    child: const Text('Add items'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
