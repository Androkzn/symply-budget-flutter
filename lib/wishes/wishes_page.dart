import 'package:material_ui/material_ui.dart';

import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import '../theme/tokens.g.dart';
import '../ui_kit/ui_kit.dart';
import 'wish_actions.dart';

/// Wishes drill-in (More → Wishes). Structure follows RN `e112797`
/// `src/screens/budget/WishesView.tsx` under the BudgetNavigator section
/// header "Wishes" (`app/(tabs)/wishes.tsx:13`): a header row (footnote
/// subtitle + "New" pill, :118-136), FilterTabs Dreaming/Achieved/Archived
/// (:22-26, :138-143) and a two-column grid of cards (cover, title, notes,
/// cost pill, feed summary, :173-241) or an illustrated empty card
/// (:150-171). Per-wish actions live in the detail menu, as in RN
/// `WishDetailScreen.tsx:343-365`. RN's cover photos have no Flutter domain
/// equivalent (SB-WISH-1 here is text/link entries only), so every card shows
/// RN's no-cover placeholder (:194-197).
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

/// RN WishesView.tsx:28-31 formatCost: cents → '$1,200' (no cents shown when
/// whole).
String _cost(Money? m) =>
    m == null ? '' : formatMoney(m, decimals: m.minor % 100 == 0 ? 0 : 2);

/// RN WishesView.tsx:33-41 feedSummary: photos, then the other entries as
/// notes. Without a photo feature every entry (note or link) counts as a note.
String _feedSummary(Wish w) => w.entryCount == 0
    ? ''
    : '${w.entryCount} note${w.entryCount == 1 ? '' : 's'}';

/// RN WishesView.tsx:22-26 SUB_TABS.
const wishStatusLabels = {
  WishStatus.active: 'Dreaming',
  WishStatus.achieved: 'Achieved',
  WishStatus.archived: 'Archived',
};

/// RN AddWishModal.tsx:247-262: a bottom sheet over the list or detail.
Future<void> _openForm(BuildContext context, BudgetController c, [Wish? w]) =>
    showSbSheet<void>(
      context: context,
      builder: (_) => WishForm(controller: c, wish: w),
    );

const _monthAbbr = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// RN WishDetailScreen.tsx:43-52 formatWhen: 'Jul 6, 2:15 PM'.
String _when(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final m = d.minute.toString().padLeft(2, '0');
  return '${_monthAbbr[d.month - 1]} ${d.day}, $h:$m ${d.hour < 12 ? 'AM' : 'PM'}';
}

class _WishesPageState extends State<WishesPage> {
  WishStatus _tab = WishStatus.active;

  // RN WishesView.tsx:102-114 emptyCopy.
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

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final colors = SbTheme.of(context);
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final board = c.locked ? null : c.wishes;
        final list = board?.byStatus(_tab) ?? const <Wish>[];
        return Scaffold(
          body: Column(
            children: [
              SbScreenHeader(
                title: 'Wishes',
                onBack: () => Navigator.of(context).maybePop(),
              ),
              Expanded(
                child: ListView(
                  padding: EdgeInsets.fromLTRB(
                    SbSpace.base,
                    SbSpace.sm,
                    SbSpace.base,
                    SbSpace.xxl + MediaQuery.paddingOf(context).bottom,
                  ),
                  children: [
                    // RN :118-136 headerRow.
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Long-term dreams for your home & life',
                            style: SbType.footnote.style.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: SbSpace.md),
                        _NewButton(
                          onTap: c.saving ? null : () => _openForm(context, c),
                        ),
                      ],
                    ),
                    const SizedBox(height: SbSpace.base),
                    SbSegmentControl<WishStatus>(
                      key: const ValueKey('wishes-status-tabs'),
                      segments: wishStatusLabels,
                      selected: _tab,
                      scaleDown: true,
                      onChanged: (s) => setState(() => _tab = s),
                    ),
                    const SizedBox(height: SbSpace.base),
                    if (list.isEmpty)
                      _emptyCard(context, c)
                    else
                      _grid(context, c, list),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// RN :150-171 emptyCard.
  Widget _emptyCard(BuildContext context, BudgetController c) {
    final colors = SbTheme.of(context);
    final empty = _empty[_tab]!;
    return Semantics(
      container: true,
      label: '${empty.$1}. ${empty.$2}',
      child: SbCard(
        variant: SbCardVariant.surface,
        radius: SbRadius.card,
        padding: const EdgeInsets.all(SbSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: colors.surfaceSelected,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.auto_awesome_outlined,
                size: SbMetrics.iconLg,
                color: colors.primary,
              ),
            ),
            const SizedBox(height: SbSpace.xs + SbSpace.sm),
            ExcludeSemantics(
              child: Column(
                children: [
                  Text(
                    empty.$1,
                    textAlign: TextAlign.center,
                    style: SbType.headline.style.copyWith(
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: SbSpace.sm),
                  Text(
                    empty.$2,
                    textAlign: TextAlign.center,
                    style: SbType.subheadline.style.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            if (_tab == WishStatus.active) ...[
              const SizedBox(height: SbSpace.base + SbSpace.sm),
              _Pill(
                label: 'Add your first wish',
                onTap: c.saving ? null : () => _openForm(context, c),
                padding: const EdgeInsets.symmetric(
                  horizontal: SbSpace.lg,
                  vertical: SbSpace.md,
                ),
                style: SbType.callout.style.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// RN :145 list: row wrap of two 48% columns, rowGap base; a wrapped
  /// line stretches its cards to the same height (RN flex default).
  Widget _grid(BuildContext context, BudgetController c, List<Wish> list) =>
      LayoutBuilder(
        builder: (context, box) {
          final gap = box.maxWidth * 0.04;
          final width = (box.maxWidth - gap) / 2;
          Widget card(Wish w) => SizedBox(
            width: width,
            child: _WishCard(controller: c, wish: w),
          );
          return Column(
            children: [
              for (var i = 0; i < list.length; i += 2) ...[
                if (i > 0) const SizedBox(height: SbSpace.base),
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      card(list[i]),
                      SizedBox(width: gap),
                      if (i + 1 < list.length) card(list[i + 1]),
                    ],
                  ),
                ),
              ],
            ],
          );
        },
      );
}

/// RN WishesView.tsx:124-135 "New" pill (primary, add icon, footnote
/// semibold white).
class _NewButton extends StatelessWidget {
  const _NewButton({required this.onTap});
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = SbTheme.of(context);
    return Semantics(
      container: true,
      label: 'New wish',
      button: true,
      excludeSemantics: true,
      child: Material(
        key: const ValueKey('wishes-new-button'),
        color: colors.primary,
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: SbSpace.base,
                vertical: SbSpace.sm,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.add, size: SbMetrics.iconMd, color: colors.white),
                  const SizedBox(width: SbSpace.xxs),
                  Text(
                    'New',
                    style: SbType.footnote.style.copyWith(
                      color: colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A primary full-radius text pill (RN emptyCta :161-169).
class _Pill extends StatelessWidget {
  const _Pill({
    required this.label,
    required this.onTap,
    required this.padding,
    required this.style,
  });
  final String label;
  final VoidCallback? onTap;
  final EdgeInsets padding;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final colors = SbTheme.of(context);
    return Material(
      color: colors.primary,
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: padding,
          child: Text(label, style: style.copyWith(color: colors.white)),
        ),
      ),
    );
  }
}

/// RN :225-230 cost pill (surfaceSelected, pricetag icon in primary,
/// caption1 medium).
class _CostPill extends StatelessWidget {
  const _CostPill(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = SbTheme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SbSpace.sm,
        vertical: SbSpace.xxs,
      ),
      decoration: BoxDecoration(
        color: colors.surfaceSelected,
        borderRadius: BorderRadius.circular(SbRadius.full),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.sell_outlined,
            size: SbMetrics.iconSm,
            color: colors.primary,
          ),
          const SizedBox(width: SbSpace.xxs),
          Flexible(
            child: Text(
              text,
              overflow: TextOverflow.ellipsis,
              style: SbType.caption1.style.copyWith(
                color: colors.textPrimary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// RN WishesView.tsx:176-239 card: 16:9 cover (placeholder + Achieved badge),
/// then title (headline, 1 line), notes (subheadline, 2 lines) and the meta
/// row (cost pill + feed summary). Tapping opens the detail.
class _WishCard extends StatelessWidget {
  const _WishCard({required this.controller, required this.wish});
  final BudgetController controller;
  final Wish wish;

  @override
  Widget build(BuildContext context) {
    final colors = SbTheme.of(context);
    final w = wish;
    final summary = _feedSummary(w);
    final notes = w.notes?.trim() ?? '';
    final a11y = [
      w.title,
      if (w.status == WishStatus.achieved) 'achieved',
      if (w.estimate != null) _cost(w.estimate),
      if (notes.isNotEmpty) notes,
      if (summary.isNotEmpty) summary,
    ].join(', ');
    return Semantics(
      container: true,
      button: true,
      label: a11y,
      excludeSemantics: true,
      child: SbCard(
        key: ValueKey('wish-${w.id}'),
        variant: SbCardVariant.surface,
        radius: SbRadius.card,
        padding: EdgeInsets.zero,
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                WishDetailPage(controller: controller, wishId: w.id),
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(SbRadius.card),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: ColoredBox(
                  color: colors.mediaImagePlaceholder,
                  child: Stack(
                    children: [
                      Center(
                        child: Icon(
                          Icons.auto_awesome_outlined,
                          size: SbMetrics.iconLg,
                          color: colors.textTertiary,
                        ),
                      ),
                      if (w.status == WishStatus.achieved)
                        Positioned(
                          top: SbSpace.md,
                          left: SbSpace.md,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: SbSpace.sm,
                              vertical: SbSpace.xxs,
                            ),
                            decoration: BoxDecoration(
                              color: colors.success,
                              borderRadius: BorderRadius.circular(
                                SbRadius.full,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.check,
                                  size: SbMetrics.iconSm,
                                  color: colors.white,
                                ),
                                const SizedBox(width: SbSpace.xxs),
                                Text(
                                  'Achieved',
                                  style: SbType.caption2.style.copyWith(
                                    color: colors.white,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(SbSpace.base),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      w.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SbType.headline.style.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                    if (notes.isNotEmpty) ...[
                      const SizedBox(height: SbSpace.xs + SbSpace.xxs),
                      Text(
                        notes,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: SbType.subheadline.style.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                    if (w.estimate != null || summary.isNotEmpty) ...[
                      const SizedBox(height: SbSpace.xs + SbSpace.xxs),
                      Wrap(
                        spacing: SbSpace.xs,
                        runSpacing: SbSpace.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (w.estimate != null) _CostPill(_cost(w.estimate)),
                          if (summary.isNotEmpty)
                            Text(
                              summary,
                              style: SbType.caption1.style.copyWith(
                                color: colors.textTertiary,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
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

  /// RN AddWishModal.tsx field: uppercase footnote label over the input
  /// (styles field gap sm, label :427-429), optional caption1 hint (:403-405).
  Widget _field(String label, Widget input, [String? hint]) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SbFormLabel(label),
      const SizedBox(height: SbSpace.sm),
      input,
      if (hint != null) ...[
        const SizedBox(height: SbSpace.xxs),
        Text(
          hint,
          style: SbType.caption1.style.copyWith(
            color: SbTheme.of(context).textSecondary,
          ),
        ),
      ],
    ],
  );

  /// RN AddWishModal.tsx:247-421: SheetHeader (✕, "New wish" / "Edit wish",
  /// hairline), fields with uppercase labels on filled inputs, and one
  /// full-width "Add wish" / "Save changes" button. RN's optional photo field
  /// (:269-305) has no Flutter domain counterpart (SB-WISH-1: notes/links).
  @override
  Widget build(BuildContext context) => Form(
    key: _key,
    child: SbSheetScaffold(
      title: widget.wish == null ? 'New wish' : 'Edit wish',
      closeKey: const ValueKey('wish-modal-close'),
      gap: SbSpace.lg,
      children: [
        _field(
          'What do you dream of?',
          SbFilledField(
            fieldKey: const ValueKey('field-title'),
            controller: _title,
            hint: 'e.g. Buy a boat',
            autofocus: widget.wish == null,
            enabled: !_working,
            validator: (v) => v == null || v.trim().isEmpty
                ? 'Give your wish a name'
                : v.length > 120
                ? 'Use 120 characters or fewer'
                : null,
          ),
        ),
        _field(
          'Notes (optional)',
          SbFilledField(
            fieldKey: const ValueKey('field-notes'),
            controller: _notes,
            hint: "Why it matters, what you're picturing…",
            minLines: 3,
            maxLines: 6,
            enabled: !_working,
            validator: (v) =>
                (v ?? '').length > 1000 ? 'Use 1000 characters or fewer' : null,
          ),
        ),
        _field(
          'Ballpark cost (optional)',
          SbFilledField(
            fieldKey: const ValueKey('field-estimate'),
            controller: _estimate,
            prefix: '\$',
            hint: '0',
            enabled: !_working,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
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
          'Just a rough idea — a wish is never part of your budget math.',
        ),
        // Flutter-only field (SB-WISH-1 target date); RN has no counterpart.
        _field(
          'Target date (optional)',
          SbFilledField(
            fieldKey: const ValueKey('field-targetDate'),
            controller: _date,
            hint: 'YYYY-MM-DD',
            enabled: !_working,
            validator: (v) =>
                v == null || v.trim().isEmpty || isIsoDate(v.trim())
                ? null
                : 'Use YYYY-MM-DD',
          ),
        ),
        SbSheetButton(
          key: const ValueKey('wish-modal-save'),
          label: widget.wish == null ? 'Add wish' : 'Save changes',
          busy: _working,
          onPressed: _save,
        ),
      ],
    ),
  );
}

/// Feed of notes and links for one wish. Structure follows RN `e112797`
/// `src/screens/budget/WishDetailScreen.tsx`: a back header titled with the
/// wish and an ellipsis menu (:372-383, actions :343-365), a hero card with
/// notes and the "Ballpark" cost pill (:404-453), the feed or its empty copy
/// (:455-470) and a composer at the bottom.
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

enum _WishAction {
  edit,
  moveUp,
  moveDown,
  achieve,
  dream,
  archive,
  unarchive,
  delete,
}

enum _EntryAction { edit, remove }

class _WishDetailPageState extends State<WishDetailPage> {
  final _note = TextEditingController();

  /// RN :72 editingNote: the composer edits this note instead of adding.
  WishEntry? _editingNote;

  @override
  void initState() {
    super.initState();
    _note.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  /// RN :573-580 AddLinkModal, adding or (startEditLink) editing a link.
  Future<void> _linkSheet([WishEntry? editing]) async {
    final c = widget.controller;
    final input = await showSbSheet<({String url, String title, String price})>(
      context: context,
      builder: (_) => _LinkSheet(
        initial: editing == null
            ? null
            : (
                url: editing.url ?? '',
                title: editing.linkTitle ?? '',
                price: editing.price?.toDecimalString() ?? '',
              ),
      ),
    );
    if (input == null || !mounted) return;
    Money? price() => input.price.trim().isEmpty
        ? null
        : Money.parse(input.price, c.view.currency);
    await _run(
      context,
      () => editing == null
          ? c.addWishLink(
              widget.wishId,
              url: input.url,
              title: input.title,
              price: price(),
            )
          : c.editWishLink(
              editing.id,
              url: input.url,
              title: input.title,
              price: price(),
            ),
    );
  }

  /// RN :237-300 openEntryMenu, Android branch (Alert.alert, :290-297):
  /// title "Note" / "Link", Edit, Remove (destructive), Cancel. RN's Reply
  /// and Open actions are not ported (NOTES).
  Future<void> _entryMenu(WishEntry e) async {
    final c = widget.controller;
    if (c.saving) return;
    final colors = SbTheme.of(context);
    final action = await showDialog<_EntryAction>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(e.isLink ? 'Link' : 'Note'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, _EntryAction.edit),
            child: const Text('Edit'),
          ),
          TextButton(
            key: const ValueKey('wish-entry-remove'),
            onPressed: () => Navigator.pop(context, _EntryAction.remove),
            child: Text('Remove', style: TextStyle(color: colors.errorText)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (action == null || !mounted) return;
    switch (action) {
      case _EntryAction.remove:
        await _run(context, () => c.deleteWishEntry(e.id));
        if (_editingNote?.id == e.id && mounted) _cancelEdit();
      case _EntryAction.edit when e.isLink:
        await _linkSheet(e);
      case _EntryAction.edit:
        setState(() => _editingNote = e);
        _note.text = e.body ?? '';
    }
  }

  void _cancelEdit() {
    setState(() => _editingNote = null);
    _note.clear();
  }

  /// RN :~410 submitComposer: send a new note, or save the edited one.
  Future<void> _submitNote(Wish wish) async {
    final c = widget.controller;
    final text = _note.text;
    final editing = _editingNote;
    if (await _run(
          context,
          () => editing == null
              ? c.addWishNote(wish.id, text)
              : c.editWishNote(editing.id, text),
        ) &&
        mounted) {
      _cancelEdit();
    }
  }

  /// RN EntryRow (:631-745, styles entry :911-922): radius lg, hairline
  /// border, padding md, gap sm; author header (avatar, "You"/"Someone"
  /// footnote semibold, caption2 time); link row (40 pt link chip, subheadline
  /// semibold accent title, caption1 url); body; price pill. Long-press opens
  /// the entry menu (:658, :476).
  Widget _entryRow(BudgetController c, WishEntry e) {
    final colors = SbTheme.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final mine = e.createdBy == c.memberId;
    final name = mine ? 'You' : 'Someone';
    return Semantics(
      onLongPressHint: 'Entry actions',
      child: Material(
        key: ValueKey('entry-${e.id}'),
        color: colors.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SbRadius.lg),
          side: BorderSide(color: colors.divider, width: sbHairline * 2),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onLongPress: () => _entryMenu(e),
          child: Padding(
            padding: const EdgeInsets.all(SbSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 14,
                      backgroundColor: colors.surfaceSelected,
                      child: Text(
                        name[0],
                        style: SbType.caption1.style.copyWith(
                          fontWeight: FontWeight.w600,
                          color: colors.primaryDark,
                        ),
                      ),
                    ),
                    const SizedBox(width: SbSpace.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            maxLines: 1,
                            style: SbType.footnote.style.copyWith(
                              fontWeight: FontWeight.w600,
                              color: colors.textPrimary,
                            ),
                          ),
                          Text(
                            _when(e.createdAt),
                            style: SbType.caption2.style.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (e.isLink) ...[
                  const SizedBox(height: SbSpace.sm),
                  Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: colors.surfaceSelected,
                          borderRadius: BorderRadius.circular(SbRadius.md),
                        ),
                        child: Icon(Icons.link, color: accent),
                      ),
                      const SizedBox(width: SbSpace.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              e.linkTitle?.isNotEmpty == true
                                  ? e.linkTitle!
                                  : e.url!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: SbType.subheadline.style.copyWith(
                                fontWeight: FontWeight.w600,
                                color: accent,
                              ),
                            ),
                            if (e.linkTitle?.isNotEmpty == true)
                              Text(
                                e.url!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: SbType.caption1.style.copyWith(
                                  color: colors.textSecondary,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
                if (e.body?.isNotEmpty == true) ...[
                  const SizedBox(height: SbSpace.sm),
                  Text(
                    e.body!,
                    style: SbType.body.style.copyWith(
                      color: colors.textPrimary,
                    ),
                  ),
                ],
                if (e.price != null) ...[
                  const SizedBox(height: SbSpace.sm),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: SbSpace.sm,
                      vertical: SbSpace.xxs,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surfaceSelected,
                      borderRadius: BorderRadius.circular(SbRadius.full),
                    ),
                    child: Text(
                      _cost(e.price),
                      style: SbType.caption1.style.copyWith(
                        fontWeight: FontWeight.w600,
                        color: accent,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// RN composerIcon / sendButton (:958-984): 40 pt circles inside a 48 dp
  /// hit area (AC-UI-01).
  Widget _round({
    required String tooltip,
    required IconData icon,
    required Color background,
    required Color foreground,
    required VoidCallback? onPressed,
    Widget? child,
  }) => Tooltip(
    message: tooltip,
    child: Semantics(
      button: true,
      enabled: onPressed != null,
      label: tooltip,
      excludeSemantics: true,
      child: SizedBox(
        width: 48,
        height: 48,
        child: Center(
          child: Material(
            color: background,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: SizedBox(
                width: 40,
                height: 40,
                child: Center(
                  child: child ?? Icon(icon, size: 22, color: foreground),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  /// RN :483-560: optional "Editing note" banner, then the composer row (link
  /// button, rounded note input, round send button) on a hairline top rule.
  /// RN's photo button (:510-518) has no Flutter domain counterpart.
  Widget _composer(BudgetController c, Wish wish) {
    final colors = SbTheme.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final editing = _editingNote != null;
    final canSend = _note.text.trim().isNotEmpty && !c.saving;
    final field = OutlineInputBorder(
      borderRadius: BorderRadius.circular(SbRadius.xl),
      borderSide: BorderSide(color: colors.divider, width: sbHairline * 2),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (editing)
          Container(
            padding: const EdgeInsets.only(left: SbSpace.base),
            decoration: BoxDecoration(
              color: colors.surfaceSelected,
              border: Border(top: BorderSide(color: colors.divider)),
            ),
            child: Row(
              children: [
                Icon(Icons.edit, size: 16, color: accent),
                const SizedBox(width: SbSpace.xs),
                Expanded(
                  child: Text(
                    'Editing note',
                    maxLines: 1,
                    style: SbType.caption1.style.copyWith(
                      fontWeight: FontWeight.w500,
                      color: colors.textSecondary,
                    ),
                  ),
                ),
                TextButton(
                  key: const ValueKey('wish-cancel-edit'),
                  onPressed: _cancelEdit,
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ),
        Container(
          padding: const EdgeInsets.fromLTRB(
            SbSpace.sm,
            SbSpace.xs,
            SbSpace.sm,
            SbSpace.sm,
          ),
          decoration: BoxDecoration(
            color: colors.backgroundMain,
            border: Border(top: BorderSide(color: colors.divider)),
          ),
          child: SafeArea(
            top: false,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                _round(
                  tooltip: 'Add link',
                  icon: Icons.link,
                  background: colors.backgroundSecondary,
                  foreground: accent,
                  onPressed: c.saving ? null : () => _linkSheet(),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: TextField(
                      key: const ValueKey('field-note'),
                      controller: _note,
                      enabled: !c.saving,
                      minLines: 1,
                      maxLines: 5,
                      style: SbType.body.style.copyWith(
                        color: colors.textPrimary,
                      ),
                      decoration: InputDecoration(
                        hintText: editing ? 'Edit note…' : 'Add a note…',
                        hintStyle: SbType.body.style.copyWith(
                          color: colors.textSecondary,
                        ),
                        filled: true,
                        fillColor: colors.backgroundSecondary,
                        isDense: true,
                        constraints: const BoxConstraints(minHeight: 48),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: SbSpace.base,
                          vertical: SbSpace.sm + 2,
                        ),
                        border: field,
                        enabledBorder: field,
                        disabledBorder: field,
                        focusedBorder: field.copyWith(
                          borderSide: BorderSide(color: accent, width: 1.5),
                        ),
                      ),
                    ),
                  ),
                ),
                _round(
                  tooltip: editing ? 'Save note' : 'Send note',
                  icon: editing ? Icons.check : Icons.arrow_upward,
                  background: canSend || c.saving
                      ? accent
                      : colors.actionDisabled,
                  foreground: Theme.of(context).colorScheme.onPrimary,
                  onPressed: canSend ? () => _submitNote(wish) : null,
                  child: c.saving
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Theme.of(context).colorScheme.onPrimary,
                          ),
                        )
                      : null,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// RN WishDetailScreen.tsx:320-341 confirmDeleteWish; RN pops back after.
  Future<void> _delete(Wish wish) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete wish?'),
        content: const Text(
          'This removes the wish and its whole feed. This cannot be undone.',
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
    if (ok != true || !mounted) return;
    if (await _run(context, () => widget.controller.deleteWish(wish.id)) &&
        mounted) {
      Navigator.of(context).maybePop();
    }
  }

  Future<void> _act(_WishAction action, Wish wish) async {
    final c = widget.controller;
    switch (action) {
      case _WishAction.edit:
        await _openForm(context, c, wish);
      case _WishAction.moveUp:
        await _run(context, () => c.moveWish(wish.id, -1));
      case _WishAction.moveDown:
        await _run(context, () => c.moveWish(wish.id, 1));
      case _WishAction.achieve:
        await _run(context, () => c.completeWish(wish.id));
      case _WishAction.dream || _WishAction.unarchive:
        await _run(context, () => c.reopenWish(wish.id));
      case _WishAction.archive:
        await _run(
          context,
          () => c.setWishStatus(wish.id, WishStatus.archived),
        );
      case _WishAction.delete:
        await _delete(wish);
    }
  }

  /// RN :343-365 openMenu, in RN order. Move up/down: SB-WISH-1 ordering
  /// (RN keeps `sort_order` but has no reorder control; see NOTES).
  Widget _menu(BudgetController c, Wish wish) {
    final colors = SbTheme.of(context);
    final active = c.wishes.byStatus(WishStatus.active);
    final index = active.indexWhere((w) => w.id == wish.id);
    final items = <(_WishAction, String, bool)>[
      (_WishAction.edit, 'Edit details', true),
      if (wish.status == WishStatus.active) ...[
        (_WishAction.moveUp, 'Move up', index > 0),
        (_WishAction.moveDown, 'Move down', index < active.length - 1),
      ],
      wish.status == WishStatus.achieved
          ? (_WishAction.dream, 'Move back to dreaming', true)
          : (_WishAction.achieve, 'Mark as achieved', true),
      wish.status == WishStatus.archived
          ? (_WishAction.unarchive, 'Unarchive', true)
          : (_WishAction.archive, 'Archive', true),
      (_WishAction.delete, 'Delete wish', true),
    ];
    return PopupMenuButton<_WishAction>(
      key: const ValueKey('wishdetail-menu'),
      tooltip: 'Wish actions',
      enabled: !c.saving,
      icon: Icon(
        Icons.more_horiz,
        size: SbMetrics.iconLg,
        color: colors.textPrimary,
      ),
      onSelected: (a) => _act(a, wish),
      itemBuilder: (_) => [
        for (final (action, label, enabled) in items)
          PopupMenuItem(
            value: action,
            enabled: enabled,
            child: Text(
              label,
              style: action == _WishAction.delete
                  ? TextStyle(color: colors.errorText)
                  : null,
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final colors = SbTheme.of(context);
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final wish = c.locked ? null : c.wishes.wish(widget.wishId);
        void back() => Navigator.of(context).maybePop();
        if (wish == null) {
          return Scaffold(
            body: Column(
              children: [
                SbScreenHeader(title: 'Wish', onBack: back),
                const Expanded(
                  child: Center(child: Text('This wish no longer exists.')),
                ),
              ],
            ),
          );
        }
        final entries = c.wishes.entries(wish.id);
        final notes = wish.notes?.trim() ?? '';
        return Scaffold(
          body: Column(
            children: [
              SbScreenHeader(
                title: wish.title,
                onBack: back,
                trailing: _menu(c, wish),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(
                    SbSpace.base,
                    SbSpace.sm,
                    SbSpace.base,
                    SbSpace.base,
                  ),
                  children: [
                    // RN :404-453 hero (no cover photo in this app).
                    SbCard(
                      key: const ValueKey('wishdetail-hero'),
                      variant: SbCardVariant.surface,
                      radius: SbRadius.card,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (notes.isNotEmpty)
                            Text(
                              notes,
                              style: SbType.subheadline.style.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                          if (notes.isNotEmpty && wish.estimate != null)
                            const SizedBox(height: SbSpace.sm),
                          if (wish.estimate != null)
                            _CostPill('Ballpark ${_cost(wish.estimate)}'),
                          if (wish.targetDate != null) ...[
                            const SizedBox(height: SbSpace.sm),
                            Text(
                              'Target ${formatIsoMonthDay(wish.targetDate!, withYear: true)}',
                              style: SbType.caption1.style.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                          ],
                          if (notes.isEmpty &&
                              wish.estimate == null &&
                              wish.targetDate == null)
                            Text(
                              wishStatusLabels[wish.status]!,
                              style: SbType.subheadline.style.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: SbSpace.base),
                    if (entries.isEmpty)
                      // RN :455-460 emptyFeed (photos are not part of this
                      // app, so the copy drops "a photo you love").
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: SbSpace.xl,
                          horizontal: SbSpace.base,
                        ),
                        child: Column(
                          children: [
                            Icon(
                              Icons.forum_outlined,
                              size: SbMetrics.iconLg,
                              color: colors.textTertiary,
                            ),
                            const SizedBox(height: SbSpace.sm),
                            Text(
                              'Start collecting toward this dream — drop in a '
                              'note or a link to something you found.',
                              textAlign: TextAlign.center,
                              style: SbType.subheadline.style.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    for (final e in entries)
                      Padding(
                        padding: const EdgeInsets.only(bottom: SbSpace.md),
                        child: _entryRow(c, e),
                      ),
                  ],
                ),
              ),
              _composer(c, wish),
            ],
          ),
        );
      },
    );
  }
}

/// RN WishDetailScreen.tsx:746-845 AddLinkModal: SheetHeader "Add a link" /
/// "Edit link" (✕, hairline), url, label and `$` price inputs on filled
/// fields (styles linkBody :991, linkInput :992-998, priceRow :999), then a
/// full-width "Add link" / "Save link".
class _LinkSheet extends StatefulWidget {
  const _LinkSheet({this.initial});
  final ({String url, String title, String price})? initial;
  @override
  State<_LinkSheet> createState() => _LinkSheetState();
}

class _LinkSheetState extends State<_LinkSheet> {
  late final _url = TextEditingController(text: widget.initial?.url);
  late final _title = TextEditingController(text: widget.initial?.title);
  late final _price = TextEditingController(text: widget.initial?.price);

  @override
  void dispose() {
    _url.dispose();
    _title.dispose();
    _price.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.initial != null;
    return SbSheetScaffold(
      title: editing ? 'Edit link' : 'Add a link',
      closeKey: const ValueKey('wish-link-close'),
      gap: SbSpace.md,
      children: [
        SbFilledField(
          fieldKey: const ValueKey('field-url'),
          controller: _url,
          hint: 'Paste a link (a listing, an idea…)',
          keyboardType: TextInputType.url,
          autofocus: !editing,
        ),
        SbFilledField(
          fieldKey: const ValueKey('field-linkTitle'),
          controller: _title,
          hint: 'Label (optional) — e.g. “The one I love”',
        ),
        SbFilledField(
          fieldKey: const ValueKey('field-price'),
          controller: _price,
          prefix: '\$',
          hint: 'Price (optional)',
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
        ),
        SbSheetButton(
          key: const ValueKey('wish-link-submit'),
          label: editing ? 'Save link' : 'Add link',
          onPressed: () => Navigator.pop(context, (
            url: _url.text,
            title: _title.text,
            price: _price.text,
          )),
        ),
      ],
    );
  }
}
