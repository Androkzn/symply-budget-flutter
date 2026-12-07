import 'package:material_ui/material_ui.dart';

import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import '../theme/tokens.g.dart';
import '../ui_kit/ui_kit.dart';
import 'wish_actions.dart';

/// Standalone wishes list. Layout follows RN `e112797`
/// `src/screens/budget/WishesView.tsx`: a header row (caption subtitle + "New"
/// action), FilterTabs sub-tabs, and a grid of cards (cover, title, notes,
/// cost pill, feed summary) or an illustrated empty state. RN's cover images
/// have no Flutter domain equivalent (no photo feature is ported — SB-WISH-1
/// is text/link entries only), so cards show a status icon instead; this is
/// a scope limit, not a restyle choice (noted in NOTES.md). The parent owns
/// navigation and the controller.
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

/// RN WishesView.tsx formatCost: cents → '$1,200' (no cents shown when
/// whole).
String _cost(Money? m) =>
    m == null ? '' : formatMoney(m, decimals: m.minor % 100 == 0 ? 0 : 2);

class _WishesPageState extends State<WishesPage> {
  WishStatus _tab = WishStatus.active;

  // RN WishesView.tsx emptyCopy.
  static const _empty = {
    WishStatus.active: (
      'Dream a little',
      'A boat, a kitchen remodel, a big trip — add the things you’re saving '
          'toward someday.',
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
              // RN WishesView.tsx headerRow: a caption subtitle above the
              // sub-tabs ("New" is already the FAB below).
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Long-term dreams for your home & life',
                    style: SbText.label(context),
                  ),
                ),
              ),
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
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Semantics(
                            container: true,
                            label: '${empty.$1}. ${empty.$2}',
                            child: SbCard(
                              variant: SbCardVariant.surface,
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  CircleAvatar(
                                    radius: 28,
                                    backgroundColor: Theme.of(
                                      context,
                                    ).colorScheme.primaryContainer,
                                    child: Icon(
                                      Icons.auto_awesome_outlined,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.primary,
                                    ),
                                  ),
                                  const SizedBox(height: SbSpace.sm),
                                  Text(
                                    empty.$1,
                                    textAlign: TextAlign.center,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.titleMedium,
                                  ),
                                  const SizedBox(height: SbSpace.xxs),
                                  Text(
                                    empty.$2,
                                    textAlign: TextAlign.center,
                                    style: SbText.label(context),
                                  ),
                                  if (_tab == WishStatus.active) ...[
                                    const SizedBox(height: SbSpace.md),
                                    FilledButton(
                                      onPressed: () => _form(),
                                      child: const Text(
                                        'Add your first wish',
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      )
                    : ListView(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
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

  /// RN WishesView.tsx card: a cover (here a status icon — no photo feature
  /// is ported, see the class doc), title, notes, and a meta row of a cost
  /// pill plus the feed summary. The row stays a keyed [ListTile] (not a
  /// restyled container) because the two-device journey
  /// (`integration_test/android_two_device_household_test.dart`) finds wish
  /// rows by `ListTile` type and key.
  Widget _tile(BudgetController c, Wish w, int index, int count) {
    final busy = c.saving;
    final achieved = w.status == WishStatus.achieved;
    final sub = [
      if (w.notes != null && w.notes!.isNotEmpty) w.notes!,
      if (w.entryCount > 0)
        '${w.entryCount} ${w.entryCount == 1 ? 'item' : 'items'} in feed',
    ].join(' · ');
    final subA11y = [
      if (w.estimate != null) _cost(w.estimate),
      if (w.targetDate != null) 'by ${formatIsoMonthDay(w.targetDate!)}',
      if (sub.isNotEmpty) sub,
    ].join(', ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
      child: Semantics(
        container: true,
        label:
            '${w.title}, ${_labels[w.status]!.toLowerCase()}'
            '${subA11y.isEmpty ? '' : ', $subA11y'}',
        child: SbCard(
          variant: SbCardVariant.surface,
          padding: EdgeInsets.zero,
          child: ListTile(
            key: ValueKey('wish-${w.id}'),
            leading: CircleAvatar(
              backgroundColor: achieved
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.surfaceContainerHighest,
              child: Icon(
                achieved ? Icons.check : Icons.auto_awesome_outlined,
                color: achieved
                    ? Theme.of(context).colorScheme.onPrimary
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            title: Text(w.title),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (sub.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2, bottom: 4),
                    child: Text(
                      sub,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: SbText.label(context),
                    ),
                  ),
                Wrap(
                  spacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (w.estimate != null)
                      SbChip(
                        _cost(w.estimate),
                        variant: SbChipVariant.primary,
                        icon: Icons.sell_outlined,
                      ),
                    if (w.targetDate != null)
                      Text(
                        'by ${formatIsoMonthDay(w.targetDate!)}',
                        style: SbType.caption1.style,
                      ),
                  ],
                ),
              ],
            ),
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
                  tooltip: achieved
                      ? 'Reopen ${w.title}'
                      : 'Mark ${w.title} achieved',
                  icon: Icon(achieved ? Icons.undo : Icons.check_circle_outline),
                  onPressed: busy
                      ? null
                      : () => _run(
                          context,
                          () => achieved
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
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: SbCard(
                    variant: SbCardVariant.surface,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (wish.notes != null) Text(wish.notes!),
                        if (wish.estimate != null) ...[
                          const SizedBox(height: SbSpace.xxs),
                          SbChip(
                            'Estimated ${_cost(wish.estimate)}',
                            variant: SbChipVariant.primary,
                            icon: Icons.sell_outlined,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                  children: [
                    for (final e in entries)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: SbCard(
                          variant: SbCardVariant.surface,
                          padding: EdgeInsets.zero,
                          child: ListTile(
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
