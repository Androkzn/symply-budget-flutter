import 'package:material_ui/material_ui.dart';

import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import 'wish_actions.dart';

/// Standalone wishes list. The parent owns navigation and the controller.
class WishesPage extends StatefulWidget {
  const WishesPage({required this.controller, super.key});
  final BudgetController controller;

  @override
  State<WishesPage> createState() => _WishesPageState();
}

String _message(Object error) => error is DomainException
    ? error.errors.map((e) => '${e.field}: ${e.code}').join(', ')
    : error is FormatException
    ? error.message
    : error is ArgumentError
    ? '${error.message}'
    : '$error';

Future<bool> _run(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
    return true;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(_message(e))));
    }
    return false;
  }
}

String _cost(Money? m) =>
    m == null ? '' : '${m.currency} ${m.toDecimalString()}';

class _WishesPageState extends State<WishesPage> {
  WishStatus _tab = WishStatus.active;

  static const _empty = {
    WishStatus.active: (
      'Dream a little',
      'Add something you are saving up for.',
    ),
    WishStatus.achieved: (
      'Nothing achieved yet',
      'Wishes you make happen will land here.',
    ),
    WishStatus.archived: (
      'Nothing archived',
      'Wishes you set aside will land here.',
    ),
  };
  static const _labels = {
    WishStatus.active: 'Active',
    WishStatus.achieved: 'Achieved',
    WishStatus.archived: 'Archived',
  };

  Future<void> _form([Wish? wish]) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => WishForm(controller: widget.controller, wish: wish),
    ),
  );

  Future<void> _delete(Wish wish) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete wish?'),
        content: Text(
          'This removes "${wish.title}" and its whole feed. '
          'This cannot be undone.',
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
      ),
    );
    if (ok == true && mounted) {
      await _run(context, () => widget.controller.deleteWish(wish.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final board = c.locked ? null : c.wishes;
        final list = board?.byStatus(_tab) ?? const <Wish>[];
        final empty = _empty[_tab]!;
        return Scaffold(
          appBar: AppBar(title: const Text('Wishes')),
          floatingActionButton: Semantics(
            label: 'New wish',
            button: true,
            child: FloatingActionButton.extended(
              onPressed: c.saving ? null : _form,
              icon: const Icon(Icons.add),
              label: const Text('New wish'),
            ),
          ),
          body: Column(
            children: [
              // Scrolls sideways at large font sizes instead of breaking
              // the segment labels mid-word.
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.all(12),
                child: SegmentedButton<WishStatus>(
                  segments: [
                    for (final s in WishStatus.values)
                      ButtonSegment(value: s, label: Text(_labels[s]!)),
                  ],
                  selected: {_tab},
                  onSelectionChanged: (s) => setState(() => _tab = s.first),
                ),
              ),
              Expanded(
                child: list.isEmpty
                    ? Center(
                        child: Semantics(
                          container: true,
                          label: '${empty.$1}. ${empty.$2}',
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                empty.$1,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              Text(empty.$2),
                            ],
                          ),
                        ),
                      )
                    : ListView(
                        children: [
                          for (var i = 0; i < list.length; i++)
                            _tile(c, list[i], i, list.length),
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _tile(BudgetController c, Wish w, int index, int count) {
    final busy = c.saving;
    final sub = [
      if (w.estimate != null) _cost(w.estimate),
      if (w.targetDate != null) 'by ${w.targetDate}',
      if (w.entryCount > 0) '${w.entryCount} in feed',
    ].join(' · ');
    return Semantics(
      container: true,
      label:
          '${w.title}, ${_labels[w.status]!.toLowerCase()}'
          '${sub.isEmpty ? '' : ', $sub'}',
      child: ListTile(
        key: ValueKey('wish-${w.id}'),
        title: Text(w.title),
        subtitle: sub.isEmpty ? null : Text(sub),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => WishDetailPage(controller: c, wishId: w.id),
          ),
        ),
        trailing: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (w.status == WishStatus.active) ...[
              IconButton(
                tooltip: 'Move ${w.title} up',
                icon: const Icon(Icons.arrow_upward),
                onPressed: busy || index == 0
                    ? null
                    : () => _run(context, () => c.moveWish(w.id, -1)),
              ),
              IconButton(
                tooltip: 'Move ${w.title} down',
                icon: const Icon(Icons.arrow_downward),
                onPressed: busy || index == count - 1
                    ? null
                    : () => _run(context, () => c.moveWish(w.id, 1)),
              ),
            ],
            IconButton(
              tooltip: w.status == WishStatus.achieved
                  ? 'Reopen ${w.title}'
                  : 'Mark ${w.title} achieved',
              icon: Icon(
                w.status == WishStatus.achieved
                    ? Icons.undo
                    : Icons.check_circle_outline,
              ),
              onPressed: busy
                  ? null
                  : () => _run(
                      context,
                      () => w.status == WishStatus.achieved
                          ? c.reopenWish(w.id)
                          : c.completeWish(w.id),
                    ),
            ),
            IconButton(
              tooltip: 'Edit ${w.title}',
              icon: const Icon(Icons.edit_outlined),
              onPressed: busy ? null : () => _form(w),
            ),
            IconButton(
              tooltip: 'Delete ${w.title}',
              icon: const Icon(Icons.delete_outline),
              onPressed: busy ? null : () => _delete(w),
            ),
          ],
        ),
      ),
    );
  }
}

/// Create/edit form. Photo/cover upload is intentionally not part of this app.
class WishForm extends StatefulWidget {
  const WishForm({required this.controller, this.wish, super.key});
  final BudgetController controller;
  final Wish? wish;

  @override
  State<WishForm> createState() => _WishFormState();
}

class _WishFormState extends State<WishForm> {
  final _key = GlobalKey<FormState>();
  late final _title = TextEditingController(text: widget.wish?.title);
  late final _notes = TextEditingController(text: widget.wish?.notes);
  late final _estimate = TextEditingController(
    text: widget.wish?.estimate?.toDecimalString(),
  );
  late final _date = TextEditingController(text: widget.wish?.targetDate);
  bool _working = false;

  @override
  void dispose() {
    for (final c in [_title, _notes, _estimate, _date]) {
      c.dispose();
    }
    super.dispose();
  }

  Money? get _money {
    final text = _estimate.text.trim();
    return text.isEmpty
        ? null
        : Money.parse(text, widget.controller.view.currency);
  }

  Future<void> _save() async {
    if (!_key.currentState!.validate()) return;
    setState(() => _working = true);
    final c = widget.controller;
    final date = _date.text.trim().isEmpty ? null : _date.text.trim();
    final ok = await _run(context, () async {
      if (widget.wish == null) {
        await c.addWish(
          title: _title.text,
          notes: _notes.text,
          estimate: _money,
          targetDate: date,
        );
      } else {
        await c.editWish(
          widget.wish!.id,
          title: _title.text,
          notes: _notes.text,
          estimate: _money,
          targetDate: date,
        );
      }
    });
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context);
    } else {
      setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.wish == null ? 'New wish' : 'Edit wish')),
    body: Form(
      key: _key,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextFormField(
            key: const ValueKey('field-title'),
            controller: _title,
            decoration: const InputDecoration(labelText: 'Wish'),
            validator: (v) => v == null || v.trim().isEmpty
                ? 'Give your wish a name'
                : v.length > 120
                ? 'Use 120 characters or fewer'
                : null,
          ),
          TextFormField(
            key: const ValueKey('field-notes'),
            controller: _notes,
            maxLines: 3,
            decoration: const InputDecoration(labelText: 'Notes (optional)'),
            validator: (v) =>
                (v ?? '').length > 1000 ? 'Use 1000 characters or fewer' : null,
          ),
          TextFormField(
            key: const ValueKey('field-estimate'),
            controller: _estimate,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Estimated cost (optional)',
            ),
            validator: (v) {
              if (v == null || v.trim().isEmpty) return null;
              try {
                final m = Money.parse(v, widget.controller.view.currency);
                return m.minor < 0 ? 'Enter 0 or more' : null;
              } catch (_) {
                return 'Enter a valid amount';
              }
            },
          ),
          TextFormField(
            key: const ValueKey('field-targetDate'),
            controller: _date,
            decoration: const InputDecoration(
              labelText: 'Target date (optional, YYYY-MM-DD)',
            ),
            validator: (v) =>
                v == null || v.trim().isEmpty || isIsoDate(v.trim())
                ? null
                : 'Use YYYY-MM-DD',
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _working ? null : _save,
            child: const Text('Save'),
          ),
          TextButton(
            onPressed: _working ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    ),
  );
}

/// Feed of notes and links for one wish.
class WishDetailPage extends StatefulWidget {
  const WishDetailPage({
    required this.controller,
    required this.wishId,
    super.key,
  });
  final BudgetController controller;
  final String wishId;

  @override
  State<WishDetailPage> createState() => _WishDetailPageState();
}

class _WishDetailPageState extends State<WishDetailPage> {
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _addLink() async {
    final input = await showDialog<({String url, String title, String price})>(
      context: context,
      builder: (_) => const _LinkDialog(),
    );
    if (input == null || !mounted) return;
    final c = widget.controller;
    await _run(
      context,
      () => c.addWishLink(
        widget.wishId,
        url: input.url,
        title: input.title,
        price: input.price.trim().isEmpty
            ? null
            : Money.parse(input.price, c.view.currency),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final wish = c.locked ? null : c.wishes.wish(widget.wishId);
        if (wish == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('Wish')),
            body: const Center(child: Text('This wish no longer exists.')),
          );
        }
        final entries = c.wishes.entries(wish.id);
        return Scaffold(
          appBar: AppBar(title: Text(wish.title)),
          body: Column(
            children: [
              if (wish.notes != null || wish.estimate != null)
                ListTile(
                  title: Text(wish.notes ?? ''),
                  subtitle: wish.estimate == null
                      ? null
                      : Text('Estimated ${_cost(wish.estimate)}'),
                ),
              Expanded(
                child: ListView(
                  children: [
                    for (final e in entries)
                      ListTile(
                        key: ValueKey('entry-${e.id}'),
                        leading: Icon(e.isLink ? Icons.link : Icons.notes),
                        title: Text(
                          e.isLink ? (e.linkTitle ?? e.url!) : e.body!,
                        ),
                        subtitle: e.isLink
                            ? Text(
                                [
                                  e.url!,
                                  if (e.price != null) _cost(e.price),
                                ].join(' · '),
                              )
                            : null,
                        trailing: IconButton(
                          tooltip: 'Delete entry',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: c.saving
                              ? null
                              : () => _run(
                                  context,
                                  () => c.deleteWishEntry(e.id),
                                ),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(8),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'Add link',
                      icon: const Icon(Icons.add_link),
                      onPressed: _addLink,
                    ),
                    Expanded(
                      child: TextField(
                        key: const ValueKey('field-note'),
                        controller: _note,
                        decoration: const InputDecoration(
                          hintText: 'Write a note',
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Send note',
                      icon: const Icon(Icons.send),
                      onPressed: c.saving
                          ? null
                          : () async {
                              final text = _note.text;
                              if (await _run(
                                context,
                                () => c.addWishNote(wish.id, text),
                              )) {
                                _note.clear();
                              }
                            },
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _LinkDialog extends StatefulWidget {
  const _LinkDialog();
  @override
  State<_LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends State<_LinkDialog> {
  final _url = TextEditingController();
  final _title = TextEditingController();
  final _price = TextEditingController();

  @override
  void dispose() {
    _url.dispose();
    _title.dispose();
    _price.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Add link'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          key: const ValueKey('field-url'),
          controller: _url,
          decoration: const InputDecoration(labelText: 'URL'),
        ),
        TextField(
          key: const ValueKey('field-linkTitle'),
          controller: _title,
          decoration: const InputDecoration(labelText: 'Title (optional)'),
        ),
        TextField(
          key: const ValueKey('field-price'),
          controller: _price,
          decoration: const InputDecoration(labelText: 'Price (optional)'),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, (
          url: _url.text,
          title: _title.text,
          price: _price.text,
        )),
        child: const Text('Add'),
      ),
    ],
  );
}
