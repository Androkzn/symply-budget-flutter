part of 'budget_home.dart';

enum _EditorKind { account, category, allocation, transaction }

class _BudgetEditor extends StatefulWidget {
  const _BudgetEditor({
    required this.controller,
    required this.onLock,
    required this.month,
    required this.kind,
    this.entity,
  });
  final BudgetController controller;
  final VoidCallback onLock;
  final String month;
  final _EditorKind kind;
  final BudgetEntity? entity;

  @override
  State<_BudgetEditor> createState() => _BudgetEditorState();
}

class _BudgetEditorState extends State<_BudgetEditor> {
  final _form = GlobalKey<FormState>();
  final _fields = <String, TextEditingController>{};
  late String _kind;
  String _accountType = 'chequing';
  String? _accountId, _destinationId, _categoryId, _groupId;
  String? _error;
  bool _working = false;
  // Expense detail (AC-BUD-04): discount, tax, claim.
  bool _discount = false;
  String _taxMode = 'none';
  String _claimType = 'none';
  bool _settled = false;
  // Reuse the id on retry if group creation persisted but category saving failed.
  final _newCategoryId = newEntityId();
  final _newGroupId = newEntityId();

  TextEditingController _field(String name, [String initial = '']) =>
      _fields.putIfAbsent(name, () => TextEditingController(text: initial));

  @override
  void initState() {
    super.initState();
    final entity = widget.entity;
    final view = widget.controller.view;
    _kind = entity?.entity == EntityKind.transaction ? entity!.kind : 'expense';
    _accountId = entity?.entity == EntityKind.transaction
        ? entity!.accountId
        : view.accounts.where((a) => !a.archived).firstOrNull?.id;
    _destinationId = entity?.entity == EntityKind.transaction
        ? entity!.toAccountId
        : null;
    _categoryId = entity?.entity == EntityKind.transaction
        ? entity!.categoryId
        : view.categories.where((c) => !c.archived).firstOrNull?.id;
    _groupId = view.categoryGroups.firstOrNull?.id;
    _field('name');
    _field('group', 'Everyday');
    _field('payee', entity?.fields['payee'] as String? ?? '');
    _field('note', entity?.fields['note'] as String? ?? '');
    _field('date', entity?.fields['date'] as String? ?? '${widget.month}-01');
    final detail = entity?.entity == EntityKind.transaction ? entity : null;
    _field('tags', detail?.tags.join(', ') ?? '');
    _discount = (detail?.saved.minor ?? 0) > 0;
    _field('saved', _discount ? detail!.saved.toDecimalString() : '');
    final hasTax = (detail?.tax.minor ?? 0) > 0;
    // Only the total is stored, so a taxed row reopens as an amount line on
    // its pre-tax subtotal (budgetTaxEntry.ts:128-142).
    _taxMode = hasTax ? 'amount' : 'none';
    _field('taxRate');
    _field('taxAmount', hasTax ? detail!.tax.toDecimalString() : '');
    _claimType = detail?.claimType ?? 'none';
    _settled = detail?.claimSettled ?? false;
    _field(
      'reimbursed',
      (detail?.reimbursed.minor ?? 0) > 0
          ? detail!.reimbursed.toDecimalString()
          : '',
    );
    _field('followUp', detail?.claimFollowUpDate ?? '');
    final allocation = widget.kind == _EditorKind.allocation
        ? view.monthBudgets
              .where(
                (b) => b.categoryId == entity!.id && b.month == widget.month,
              )
              .firstOrNull
        : null;
    _field(
      'amount',
      widget.kind == _EditorKind.transaction && entity != null
          ? (hasTax ? entity.subtotal : entity.amount).toDecimalString()
          : allocation?.amount.toDecimalString() ??
                (widget.kind == _EditorKind.account
                    ? Money(0, currency: view.currency).toDecimalString()
                    : ''),
    );
  }

  @override
  void dispose() {
    for (final field in _fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  String get _title => switch (widget.kind) {
    _EditorKind.account => 'Add account',
    _EditorKind.category => 'Add category',
    _EditorKind.allocation => 'Allocate to ${widget.entity!.name}',
    _EditorKind.transaction =>
      widget.entity == null ? 'Add transaction' : 'Edit transaction',
  };

  /// RN :1817-1822 spent-date label, e.g. "Sat, Nov 1, 2026".
  String get _dateLabel {
    final date = DateTime.tryParse(_field('date').text.trim());
    if (date == null) return _field('date').text;
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return '${days[date.weekday - 1]}, ${formatMonthDayYear(date)}';
  }

  /// RN DatePickerSheet "Date of spending" (:1829-1841).
  Future<void> _pickDate() async {
    final picked = await showSbDatePicker(
      context: context,
      initial: DateTime.tryParse(_field('date').text.trim()) ?? DateTime.now(),
      title: 'Date of spending',
    );
    if (picked != null && mounted) {
      setState(() => _field('date').text = localDateKey(picked));
    }
  }

  String? _moneyError(String? value) {
    try {
      final amount = Money.parse(value ?? '', widget.controller.view.currency);
      if (widget.kind == _EditorKind.transaction && amount.minor <= 0) {
        return 'Enter an amount greater than zero.';
      }
      if (widget.kind == _EditorKind.allocation && amount.minor < 0) {
        return 'Allocation cannot be negative.';
      }
    } catch (_) {
      return 'Enter an exact amount in ${widget.controller.view.currency} '
          'with up to ${Money.exponents[widget.controller.view.currency]} decimal places.';
    }
    return null;
  }

  Future<void> _run(Future<void> Function() operation) async {
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await operation();
      if (mounted && !widget.controller.locked) Navigator.of(context).pop();
    } catch (error) {
      if (mounted && !widget.controller.locked) {
        setState(
          () => _error = error is DomainException
              ? 'Check the entered fields: $error'
              : 'Could not save. Your last saved budget is unchanged. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate() ||
        _working ||
        widget.controller.saving) {
      return;
    }
    await _run(() async {
      final controller = widget.controller;
      final view = controller.view;
      final currency = view.currency;
      switch (widget.kind) {
        case _EditorKind.account:
          await controller.addAccount(
            _field('name').text,
            Money.parse(_field('amount').text, currency),
            type: _accountType,
          );
        case _EditorKind.category:
          final groupId = _groupId ?? _newGroupId;
          if (_groupId == null &&
              !view.categoryGroups.any((g) => g.id == groupId)) {
            await controller.edit(
              entity: EntityKind.categoryGroup,
              id: groupId,
              fields: {
                'name': _field('group').text.trim(),
                'order': view.categoryGroups.length,
              },
            );
          }
          // Parent may lock while awaiting either durable write.
          if (controller.locked) return;
          await controller.edit(
            entity: EntityKind.category,
            id: _newCategoryId,
            fields: {
              'name': _field('name').text.trim(),
              'groupId': groupId,
              'order': controller.view.categories.length,
              'archived': false,
            },
          );
        case _EditorKind.allocation:
          await controller.edit(
            entity: EntityKind.monthBudget,
            id: monthBudgetId(widget.entity!.id, widget.month),
            fields: {
              'amount': Money.parse(_field('amount').text, currency).toJson(),
            },
          );
        case _EditorKind.transaction:
          final accounts = view.accounts
              .where((a) => !a.archived)
              .map((a) => a.id)
              .toSet();
          final categories = view.categories
              .where((c) => !c.archived)
              .map((c) => c.id)
              .toSet();
          if (!accounts.contains(_accountId) ||
              (_kind == 'transfer' && !accounts.contains(_destinationId)) ||
              (_kind != 'transfer' && !categories.contains(_categoryId))) {
            throw ArgumentError('Choose active accounts and a category');
          }
          final typed = Money.parse(_field('amount').text, currency);
          final expense = _kind == 'expense';
          final taxed = expense
              ? applyTax(typed, _taxLines(currency))
              : (amount: typed, tax: Money(0, currency: currency));
          final amount = taxed.amount;
          final detail = expense
              ? _detailFields(amount, taxed.tax, currency)
              : clearedDetailFields();
          if (widget.entity == null) {
            await controller.addTransaction(
              kind: _kind,
              amount: amount,
              accountId: _accountId!,
              date: _field('date').text.trim(),
              categoryId: _kind == 'transfer' ? null : _categoryId,
              toAccountId: _kind == 'transfer' ? _destinationId : null,
              payee: _field('payee').text,
              note: _field('note').text,
              detail: detail,
            );
          } else {
            await controller.edit(
              entity: EntityKind.transaction,
              id: widget.entity!.id,
              fields: {
                'kind': _kind,
                'amount': amount.toJson(),
                'accountId': _accountId,
                'date': _field('date').text.trim(),
                'categoryId': _kind == 'transfer' ? null : _categoryId,
                'toAccountId': _kind == 'transfer' ? _destinationId : null,
                'payee': _field('payee').text.trim().isEmpty
                    ? null
                    : _field('payee').text.trim(),
                'note': _field('note').text.trim().isEmpty
                    ? null
                    : _field('note').text.trim(),
                // Clear only detail the row has; add what is set.
                for (final entry in detail.entries)
                  if (entry.value != null ||
                      widget.entity!.fields.containsKey(entry.key))
                    entry.key: entry.value,
              },
            );
          }
      }
    });
  }

  List<TaxLine> _taxLines(String currency) => switch (_taxMode) {
    'rate' => [TaxLine.percent(parseTaxPercent(_field('taxRate').text))],
    'amount' => [
      TaxLine.amount(Money.parse(_field('taxAmount').text, currency)),
    ],
    _ => const [],
  };

  Map<String, Object?> _detailFields(Money amount, Money tax, String currency) {
    final claim = _claimType == 'none' ? null : _claimType;
    final reimbursed = _field('reimbursed').text.trim();
    final followUp = _field('followUp').text.trim();
    return expenseDetailFields(
      amount: amount,
      tags: parseTagInput(_field('tags').text),
      saved: _discount && _field('saved').text.trim().isNotEmpty
          ? Money.parse(_field('saved').text, currency)
          : null,
      tax: tax,
      claimType: claim,
      reimbursed: claim == null || reimbursed.isEmpty
          ? null
          : Money.parse(reimbursed, currency),
      reimbursedDate: claim == null ? null : widget.entity?.reimbursedDate,
      claimFollowUpDate: followUp.isEmpty ? null : followUp,
      claimSettled: _settled,
    );
  }

  /// Tax-inclusive total currently typed, or null while any part is invalid.
  Money? _typedPaid() {
    final currency = widget.controller.view.currency;
    try {
      return applyTax(
        Money.parse(_field('amount').text, currency),
        _taxLines(currency),
      ).amount;
    } catch (_) {
      return null;
    }
  }

  String? _nonNegativeMoney(String? value, String what) {
    final currency = widget.controller.view.currency;
    try {
      if (Money.parse(value ?? '', currency).minor < 0) {
        return '$what cannot be negative.';
      }
    } catch (_) {
      return 'Enter an exact amount in $currency '
          'with up to ${Money.exponents[currency]} decimal places.';
    }
    return null;
  }

  String? _tagsError(String? value) {
    final raw = {
      for (final part in (value ?? '').split(','))
        if (tagKey(part).isNotEmpty) tagKey(part),
    };
    return raw.length > maxTagsPerSpending
        ? 'Use at most $maxTagsPerSpending tags.'
        : null;
  }

  String? _taxRateError(String? value) {
    try {
      parseTaxPercent(value ?? '');
      return null;
    } catch (_) {
      return 'Enter a rate from 0 to 30% in steps of 0.025.';
    }
  }

  String? _reimbursedError(String? value) {
    if ((value ?? '').trim().isEmpty) return null;
    final shape = _nonNegativeMoney(value, 'Reimbursed');
    if (shape != null) return shape;
    final paid = _typedPaid();
    final back = Money.parse(value!, widget.controller.view.currency);
    // "Reimbursed can't be more than you paid" (BudgetItemFormScreen.tsx:1020).
    return paid != null && back.minor > paid.minor
        ? "Reimbursed can't be more than you paid."
        : null;
  }

  Future<void> _return() async {
    final entity = widget.entity!;
    final plan = await showSbSheet<ReturnPlan>(
      context: context,
      builder: (_) =>
          _ReturnDialog(controller: widget.controller, transaction: entity),
    );
    if (plan != null && mounted && !widget.controller.locked) {
      Navigator.of(context).pop();
    }
  }

  List<Widget> _expenseDetail(BudgetView view) {
    final currency = view.currency;
    final entity = widget.entity;
    final claimRow = entity != null && entity.isClaim;
    return [
      _text('tags', 'Tags (comma-separated, optional)', validator: _tagsError),
      SwitchListTile(
        key: const ValueKey('switch-discount'),
        contentPadding: EdgeInsets.zero,
        title: const Text('On sale / discount'),
        value: _discount,
        onChanged: (value) => setState(() => _discount = value),
      ),
      if (_discount)
        _text(
          'saved',
          'Saved on discount ($currency)',
          validator: (value) => (value ?? '').trim().isEmpty
              ? null
              : _nonNegativeMoney(value, 'Discount'),
          amount: true,
        ),
      _select('Sales tax', _taxMode, const {
        'none': 'No tax',
        'rate': 'Rate (%)',
        'amount': 'Amount from receipt',
      }, (value) => _taxMode = value!),
      if (_taxMode == 'rate')
        _text(
          'taxRate',
          'Tax rate (%)',
          validator: _taxRateError,
          amount: true,
        ),
      if (_taxMode == 'amount')
        _text(
          'taxAmount',
          'Tax amount ($currency)',
          validator: (value) => _nonNegativeMoney(value, 'Tax'),
          amount: true,
        ),
      if (_taxMode != 'none')
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Text(
            'Amount is before tax; tax is added on top.',
            key: const ValueKey('tax-hint'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      _select(
        'Insurance claim',
        _claimType,
        {'none': 'Not a claim', ...claimTypeLabels},
        (value) {
          _claimType = value!;
          if (_claimType != 'none' && _field('followUp').text.isEmpty) {
            _field('followUp').text = defaultClaimFollowUpDate(DateTime.now());
          }
        },
      ),
      if (_claimType != 'none') ...[
        _text(
          'reimbursed',
          'Reimbursed ($currency, optional)',
          validator: _reimbursedError,
          amount: true,
        ),
        SwitchListTile(
          key: const ValueKey('switch-settled'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Insurer has decided (settled)'),
          value: _settled,
          onChanged: (value) => setState(() => _settled = value),
        ),
        _text(
          'followUp',
          'Follow-up date (YYYY-MM-DD, optional)',
          validator: (value) =>
              (value ?? '').trim().isEmpty || isIsoDate(value!.trim())
              ? null
              : 'Enter a valid date as YYYY-MM-DD.',
        ),
        if (claimRow)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Text(
              [
                claimStatusLabels[claimStatus(entity)]!,
                if (reimbursedPercent(
                      entity.amount.minor,
                      entity.reimbursed.minor,
                    )
                    case final percent?)
                  formatReimbursedPercent(percent),
              ].join(' · '),
              key: const ValueKey('claim-status'),
            ),
          ),
      ],
    ];
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AnimatedBuilder(
        animation: widget.controller,
        builder: (context, _) {
          if (widget.controller.locked) return const SizedBox.shrink();
          return AlertDialog(
            title: const Text('Delete transaction?'),
            content: const Text(
              'This removes the transaction and updates account balances and monthly totals.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Delete'),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed == true &&
        mounted &&
        !widget.controller.locked &&
        !widget.controller.saving) {
      await _run(
        () => widget.controller.edit(
          entity: EntityKind.transaction,
          id: widget.entity!.id,
          delete: true,
        ),
      );
    }
  }

  Widget _text(
    String name,
    String label, {
    String? Function(String?)? validator,
    int? maxLength,
    bool amount = false,
    int lines = 1,
    String? hint,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextFormField(
      key: ValueKey('field-$name'),
      controller: _field(name),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        alignLabelWithHint: lines > 1,
      ),
      validator: validator,
      maxLength: maxLength,
      minLines: lines,
      maxLines: lines,
      keyboardType: amount
          ? const TextInputType.numberWithOptions(decimal: true, signed: true)
          : null,
    ),
  );

  Widget _select(
    String label,
    String? value,
    Map<String, String> choices,
    ValueChanged<String?> onChanged, {
    String? Function(String?)? validator,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: DropdownButtonFormField<String>(
      key: ValueKey('$label-$value-${choices.keys.join()}'),
      initialValue: choices.containsKey(value) ? value : null,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: [
        for (final entry in choices.entries)
          DropdownMenuItem(
            value: entry.key,
            child: Text(entry.value, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (next) => setState(() => onChanged(next)),
      validator:
          validator ??
          (value) => value == null ? 'Choose ${label.toLowerCase()}.' : null,
    ),
  );

  String? _nameError(String? value) => value == null || value.trim().isEmpty
      ? 'Enter a name.'
      : value.length > 60
      ? 'Use 60 characters or fewer.'
      : null;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.controller,
    builder: (context, _) {
      if (widget.controller.locked) return const SizedBox.shrink();
      final view = widget.controller.view;
      final busy = _working || widget.controller.saving;
      // RN BudgetItemFormScreen.tsx:1408-1450 inside a sheet: ScreenHeader
      // with close, centred title and the header "Save" (:1367-1386), body
      // padding 16 / gap 16 (:2283). Chrome is the shared SbSheetScaffold.
      return Form(
        key: _form,
        child: SbSheetScaffold(
          title: _title,
          closeTooltip: 'Close editor',
          closeKey: const ValueKey('budget-editor-close'),
          onClose: busy ? () {} : () => Navigator.pop(context),
          action: SbSheetAction(
            key: const ValueKey('budget-editor-save'),
            label: 'Save',
            loading: busy,
            onPressed: busy ? null : _save,
          ),
          children: [
            AbsorbPointer(
              absorbing: busy,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.kind == _EditorKind.account) ...[
                    _text(
                      'name',
                      'Account name',
                      validator: _nameError,
                      maxLength: 60,
                    ),
                    _select('Account type', _accountType, const {
                      'chequing': 'Chequing',
                      'savings': 'Savings',
                      'credit': 'Credit',
                      'cash': 'Cash',
                    }, (value) => _accountType = value!),
                    _text(
                      'amount',
                      'Opening balance (${view.currency})',
                      validator: _moneyError,
                      amount: true,
                    ),
                  ],
                  if (widget.kind == _EditorKind.category) ...[
                    _text(
                      'name',
                      'Category name',
                      validator: _nameError,
                      maxLength: 60,
                    ),
                    if (view.categoryGroups.isEmpty)
                      _text(
                        'group',
                        'Group name',
                        validator: _nameError,
                        maxLength: 60,
                      )
                    else
                      _select('Category group', _groupId, {
                        for (final group in view.categoryGroups)
                          group.id: group.name,
                      }, (value) => _groupId = value),
                  ],
                  if (widget.kind == _EditorKind.allocation) ...[
                    Text(
                      'Allocation for ${_monthLabel(context, widget.month)}',
                    ),
                    const SizedBox(height: 16),
                    _text(
                      'amount',
                      'Monthly allocation (${view.currency})',
                      validator: _moneyError,
                      amount: true,
                    ),
                  ],
                  if (widget.kind == _EditorKind.transaction) ...[
                    // RN field order (BudgetItemFormScreen.tsx):
                    // Type :1459-1514, Store :1539-1547, Amount
                    // :1617, discount/claim :1697-1741, Date
                    // :1802-1841, Category :1845-1880.
                    const SbFieldLabel('Type'),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: SbPillChoice<String>(
                        keyPrefix: 'kind',
                        value: _kind,
                        choices: const {
                          'expense': 'Expense',
                          'income': 'Income',
                          'transfer': 'Transfer',
                        },
                        onChanged: (value) => setState(() => _kind = value),
                      ),
                    ),
                    _text('payee', 'Store', hint: 'Other', maxLength: 100),
                    _text(
                      'amount',
                      'Amount (${view.currency})',
                      validator: _moneyError,
                      amount: true,
                    ),
                    if (_kind == 'expense') ..._expenseDetail(view),
                    const SbFieldLabel('Date'),
                    Padding(
                      padding: const EdgeInsets.only(
                        top: SbSpace.xs,
                        bottom: 16,
                      ),
                      child: SbPickerField(
                        key: const ValueKey('field-date'),
                        value: _dateLabel,
                        semanticLabel: 'Date $_dateLabel',
                        onTap: busy ? null : _pickDate,
                      ),
                    ),
                    _select('Account', _accountId, {
                      for (final account in view.accounts.where(
                        (a) => !a.archived,
                      ))
                        account.id: account.name,
                    }, (value) => _accountId = value),
                    if (_kind == 'transfer')
                      _select(
                        'Destination account',
                        _destinationId,
                        {
                          for (final account in view.accounts.where(
                            (a) => !a.archived,
                          ))
                            account.id: account.name,
                        },
                        (value) => _destinationId = value,
                        validator: (value) => value == null
                            ? 'Choose a destination account.'
                            : value == _accountId
                            ? 'Choose a different destination account.'
                            : null,
                      )
                    else
                      // RN picker row + "Select category" modal
                      // (BudgetItemFormScreen.tsx:1845-1880, :2041-2190).
                      Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: CategoryPickerField(
                          key: ValueKey('category-picker-$_categoryId'),
                          categories: {
                            for (final category in view.categories.where(
                              (c) => !c.archived,
                            ))
                              category.id: category.name,
                          },
                          value: _categoryId,
                          enabled: !busy,
                          onChanged: (value) =>
                              setState(() => _categoryId = value),
                        ),
                      ),
                    if (view.accounts.where((a) => !a.archived).isEmpty ||
                        (_kind != 'transfer' &&
                            view.categories.where((c) => !c.archived).isEmpty))
                      const _Notice(
                        'Close this editor and add the missing account or category using the buttons on Spending.',
                      ),
                    _text('note', 'Note (optional)', maxLength: 500, lines: 3),
                  ],
                ],
              ),
            ),
            if (_error != null) _Notice(_error!, error: true),
            if (busy)
              const LinearProgressIndicator(semanticsLabel: 'Saving budget'),
            if (widget.kind == _EditorKind.transaction &&
                widget.entity?.kind == 'expense' &&
                !widget.entity!.isClaim)
              // RN :2015-2029 bordered "Return item" row.
              OutlinedButton.icon(
                key: const ValueKey('budget-item-return'),
                onPressed: busy ? null : _return,
                style: OutlinedButton.styleFrom(
                  foregroundColor: SbTheme.of(context).textPrimary,
                  side: BorderSide(color: SbTheme.of(context).borderColor),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(SbRadius.md),
                  ),
                  minimumSize: const Size.fromHeight(48),
                ),
                icon: const Icon(Icons.keyboard_return),
                label: const Text('Return item'),
              ),
            if (widget.kind == _EditorKind.transaction && widget.entity != null)
              TextButton.icon(
                onPressed: busy ? null : _delete,
                icon: const Icon(Icons.delete_outline),
                label: const Text('Delete transaction'),
              ),
          ],
        ),
      );
    },
  );
}

/// Records a return on one spending (RN BudgetReturnSheet.tsx): seeded with
/// the full amount and today, it says before submitting whether the spending
/// will be removed or reduced.
class _ReturnDialog extends StatefulWidget {
  const _ReturnDialog({required this.controller, required this.transaction});
  final BudgetController controller;
  final BudgetEntity transaction;

  @override
  State<_ReturnDialog> createState() => _ReturnDialogState();
}

class _ReturnDialogState extends State<_ReturnDialog> {
  late final _amount = TextEditingController(
    text: widget.transaction.amount.toDecimalString(),
  );
  // RN BudgetReturnSheet.tsx:88-95: today, never before the purchase.
  late final _date = TextEditingController(
    text: () {
      final today = localDateKey(DateTime.now());
      final bought = widget.transaction.date;
      return bought.compareTo(today) > 0 ? bought : today;
    }(),
  );
  String? _error;
  bool _working = false;

  @override
  void dispose() {
    _amount.dispose();
    _date.dispose();
    super.dispose();
  }

  Money? get _refund {
    try {
      final value = Money.parse(
        _amount.text,
        widget.transaction.amount.currency,
      );
      return value.minor > 0 ? value : null;
    } catch (_) {
      return null;
    }
  }

  String get _effect {
    final refund = _refund;
    if (refund == null) return 'Enter what came back.';
    if (refund.minor >= widget.transaction.amount.minor) {
      return 'The whole amount came back, so this spending is removed.';
    }
    // RN BudgetReturnSheet.tsx:270-274.
    return 'This spending drops to '
        '${_fmt(widget.transaction.amount - refund)}.';
  }

  Future<void> _submit() async {
    final refund = _refund;
    if (refund == null) {
      setState(() => _error = 'Enter a return amount greater than zero.');
      return;
    }
    if (!isIsoDate(_date.text.trim())) {
      setState(() => _error = 'Enter a valid date as YYYY-MM-DD.');
      return;
    }
    if (widget.controller.saving || widget.controller.locked) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final plan = await widget.controller.returnTransaction(
        widget.transaction.id,
        refund,
        _date.text.trim(),
      );
      if (mounted) Navigator.of(context).pop(plan);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is DomainException
              ? 'Check the entered fields: $error'
              : 'Could not record this return. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  String _fmt(Money money) => formatMinor(money.minor, money.currency);

  bool get _full {
    final refund = _refund;
    return refund != null && refund.minor >= widget.transaction.amount.minor;
  }

  Future<void> _pickDate() async {
    final picked = await showSbDatePicker(
      context: context,
      initial: DateTime.parse(_date.text),
      first: DateTime.tryParse(widget.transaction.date),
      title: 'Return date',
    );
    if (picked != null && mounted) {
      setState(() => _date.text = localDateKey(picked));
    }
  }

  /// RN BudgetReturnSheet.tsx:187-289: title "Return", spending summary card,
  /// amount, return-date picker, effect caption, one full-width commit
  /// ("Remove spending" destructive / "Reduce to $X").
  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    final scheme = Theme.of(context).colorScheme;
    final t = widget.transaction;
    final payee = t.fields['payee'] as String?;
    final day = formatIsoMonthDay(_date.text, withYear: true);
    final refund = _refund;
    return SbSheetScaffold(
      title: 'Return',
      closeKey: const ValueKey('budget-return-close'),
      onClose: _working ? () {} : () => Navigator.pop(context),
      gap: SbSpace.md,
      children: [
        Container(
          key: const ValueKey('budget-return-summary'),
          padding: const EdgeInsets.all(SbSpace.md),
          decoration: BoxDecoration(
            color: sb.groupedListBackground,
            borderRadius: BorderRadius.circular(SbRadius.md),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      payee == null || payee.isEmpty ? 'Spending' : payee,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SbType.body.style.copyWith(
                        fontWeight: FontWeight.w600,
                        color: sb.textPrimary,
                      ),
                    ),
                    Text(
                      formatIsoMonthDay(t.date, withYear: true),
                      style: SbType.caption1.style.copyWith(
                        color: sb.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: SbSpace.sm),
              Text(
                _fmt(t.amount),
                style: SbType.body.style.copyWith(
                  fontWeight: FontWeight.w600,
                  color: sb.textPrimary,
                ),
              ),
            ],
          ),
        ),
        TextField(
          key: const ValueKey('field-returnAmount'),
          controller: _amount,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            labelText: 'Amount returned',
            hintText: '0.00',
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SbFieldLabel('Return date'),
        SbPickerField(
          key: const ValueKey('field-returnDate'),
          value: day,
          semanticLabel: 'Return date $day',
          onTap: _working ? null : _pickDate,
        ),
        Text(
          _effect,
          key: const ValueKey('return-effect'),
          style: SbType.caption1.style.copyWith(color: sb.textSecondary),
        ),
        if (_error != null) _Notice(_error!, error: true),
        FilledButton(
          key: const ValueKey('budget-return-submit'),
          onPressed: _working || refund == null ? null : _submit,
          style: FilledButton.styleFrom(
            backgroundColor: _full ? scheme.error : null,
            foregroundColor: _full ? scheme.onError : null,
            minimumSize: const Size.fromHeight(48),
          ),
          child: Text(
            _full
                ? 'Remove spending'
                : 'Reduce to ${_fmt(t.amount - (refund ?? Money(0, currency: t.amount.currency)))}',
          ),
        ),
      ],
    );
  }
}
