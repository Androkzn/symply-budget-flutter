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
          ? entity.amount.toDecimalString()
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
          final amount = Money.parse(_field('amount').text, currency);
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
              },
            );
          }
      }
    });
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
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextFormField(
      key: ValueKey('field-$name'),
      controller: _field(name),
      decoration: InputDecoration(
        labelText: label,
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
      return SafeArea(
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Form(
                  key: _form,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              header: true,
                              child: Text(
                                _title,
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Lock budget',
                            onPressed: widget.onLock,
                            icon: const Icon(Icons.lock_outline),
                          ),
                          IconButton(
                            tooltip: 'Close editor',
                            onPressed: busy
                                ? null
                                : () => Navigator.pop(context),
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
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
                              _select('Transaction type', _kind, const {
                                'expense': 'Expense',
                                'income': 'Income',
                                'transfer': 'Transfer',
                              }, (value) => _kind = value!),
                              _text(
                                'amount',
                                'Amount (${view.currency})',
                                validator: _moneyError,
                                amount: true,
                              ),
                              _text(
                                'date',
                                'Date (YYYY-MM-DD)',
                                validator: (value) => isIsoDate(value?.trim())
                                    ? null
                                    : 'Enter a valid date as YYYY-MM-DD.',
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
                                _select('Category', _categoryId, {
                                  for (final category in view.categories.where(
                                    (c) => !c.archived,
                                  ))
                                    category.id: category.name,
                                }, (value) => _categoryId = value),
                              if (view.accounts
                                      .where((a) => !a.archived)
                                      .isEmpty ||
                                  (_kind != 'transfer' &&
                                      view.categories
                                          .where((c) => !c.archived)
                                          .isEmpty))
                                const _Notice(
                                  'Close this editor and add the missing account or category using the buttons on Spending.',
                                ),
                              _text(
                                'payee',
                                'Payee (optional)',
                                maxLength: 100,
                              ),
                              _text(
                                'note',
                                'Note (optional)',
                                maxLength: 500,
                                lines: 3,
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (_error != null) _Notice(_error!, error: true),
                      if (busy)
                        const Padding(
                          padding: EdgeInsets.all(12),
                          child: LinearProgressIndicator(
                            semanticsLabel: 'Saving budget',
                          ),
                        ),
                      FilledButton(
                        onPressed: busy ? null : _save,
                        child: Text(busy ? 'Saving…' : 'Save'),
                      ),
                      if (widget.kind == _EditorKind.transaction &&
                          widget.entity != null)
                        TextButton.icon(
                          onPressed: busy ? null : _delete,
                          icon: const Icon(Icons.delete_outline),
                          label: const Text('Delete transaction'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
