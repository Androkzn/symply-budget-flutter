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

Future<void> _openForm(BuildContext context, BudgetController c, [Wish? w]) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WishForm(controller: c, wish: w),
      ),
    );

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
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: SbCard(
                          variant: SbCardVariant.surface,
                          padding: EdgeInsets.zero,
                          child: ListTile(
                            key: ValueKey('entry-${e.id}'),
                            leading: Icon(
                              e.isLink ? Icons.link : Icons.notes,
                              color: colors.primary,
                            ),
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
              SafeArea(
                top: false,
                child: Padding(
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
