// The Spending tab (U5, AC-UI-PARITY-SPENDING): a port of RN e112797
// src/screens/budget/BudgetSpendingsView.tsx (Spent tab) built only from data
// the Flutter app already has. See the U5 NOTES for the section checklist and
// the proposals (Monthly payments, Deposits, claims ledger, category colours).
import 'package:material_ui/material_ui.dart';

import '../domain/money.dart';
import '../domain/projections.dart';
import '../domain/spending.dart';
import '../domain/state.dart';
import '../theme/tokens.g.dart';
import '../ui_kit/ui_kit.dart';

/// RN BudgetScreen section bar: "Spent" | "Monthly".
enum SpendingSegment { spent, monthly }

/// Month figures the Spent tab draws above its list.
class SpentMonth {
  const SpentMonth({
    required this.expenses,
    required this.other,
    required this.totalSpent,
    required this.saved,
    required this.tax,
    required this.claims,
  });

  /// Live expenses dated in the month, newest first (RN "Spent this month").
  final List<BudgetEntity> expenses;

  /// Income and transfers dated in the month, newest first. RN keeps income
  /// on Savings and has no transfers; Flutter edits them here (NOTES D2).
  final List<BudgetEntity> other;
  final Money totalSpent, saved, tax;
  final SpentClaims claims;
}

/// RN useClaimsSummary.ts: this month's claim count, pending count and
/// per-type counts, plus the count across every month.
class SpentClaims {
  const SpentClaims({
    required this.count,
    required this.pendingCount,
    required this.byType,
    required this.totalCount,
  });
  final int count, pendingCount, totalCount;
  final Map<String, int> byType;
}

int _newestFirst(BudgetEntity a, BudgetEntity b) {
  final date = b.date.compareTo(a.date);
  return date != 0 ? date : b.updatedAt.compareTo(a.updatedAt);
}

SpentMonth spentMonth(BudgetView view, String month, MonthSummary summary) {
  final rows =
      view.transactions
          .where((t) => !t.deleted && t.date.startsWith('$month-'))
          .toList()
        ..sort(_newestFirst);
  final extras = spendingExtras(view, month);
  final monthClaims = calculateClaimStats(rows, view.currency);
  return SpentMonth(
    expenses: [
      for (final t in rows)
        if (t.kind == 'expense') t,
    ],
    other: [
      for (final t in rows)
        if (t.kind != 'expense') t,
    ],
    totalSpent: summary.totals.spent,
    saved: extras.saved,
    tax: extras.tax,
    claims: SpentClaims(
      count: monthClaims.count,
      pendingCount: monthClaims.pendingCount,
      byType: {for (final t in monthClaims.byType) t.type: t.count},
      totalCount: view.transactions
          .where((t) => !t.deleted && t.isClaim)
          .length,
    ),
  );
}

/// RN BudgetSpendingsView.tsx Spent tab, top to bottom: Total spent, the
/// Saved / Deposits / Taxes card, Insurance claims, "Spent this month".
class SpentView extends StatelessWidget {
  const SpentView({
    super.key,
    required this.view,
    required this.data,
    required this.money,
    required this.busy,
    required this.onEdit,
    required this.onSeeAll,
    required this.onFilter,
    required this.onSelect,
    required this.onClaims,
  });

  final BudgetView view;
  final SpentMonth data;
  final String Function(Money) money;
  final bool busy;
  final ValueChanged<BudgetEntity> onEdit;
  final VoidCallback onSeeAll, onFilter, onSelect, onClaims;

  @override
  Widget build(BuildContext context) {
    final hasSpent = data.expenses.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasSpent) _TotalSpent(money(data.totalSpent)),
        if (data.saved.minor > 0 || data.tax.minor > 0)
          _ExtrasCard(
            figures: [
              if (data.saved.minor > 0) (_Extra.saved, money(data.saved)),
              if (data.tax.minor > 0) (_Extra.taxes, money(data.tax)),
            ],
          ),
        if (data.claims.totalCount > 0)
          _ClaimsLink(claims: data.claims, onTap: onClaims),
        if (hasSpent)
          SpendingSection(
            title: 'Spent this month',
            sectionKey: const Key('spending-spent-section'),
            seeAll: onSeeAll,
            toolbar: _Toolbar(
              onFilter: busy ? null : onFilter,
              onSelect: busy ? null : onSelect,
            ),
            rows: [
              for (final t in data.expenses)
                SpendingRow(
                  view: view,
                  transaction: t,
                  money: money,
                  onTap: busy ? null : () => onEdit(t),
                ),
            ],
          ),
        if (!hasSpent)
          Padding(
            key: const Key('spending-empty'),
            padding: const EdgeInsets.symmetric(vertical: SbSpace.xl),
            child: Text(
              'Nothing spent this month yet. Tap + to record something you '
              'paid for.',
              textAlign: TextAlign.center,
              style: SbType.body.style.copyWith(
                color: SbTheme.of(context).textSecondary,
              ),
            ),
          ),
        if (data.other.isNotEmpty)
          SpendingSection(
            title: 'Income & transfers',
            sectionKey: const Key('spending-other-section'),
            rows: [
              for (final t in data.other)
                SpendingRow(
                  view: view,
                  transaction: t,
                  money: money,
                  onTap: busy ? null : () => onEdit(t),
                ),
            ],
          ),
      ],
    );
  }
}

/// BudgetSpendingsView.tsx styles.spentTotalRow: teal@10 % fill, teal@40 %
/// hairline, radius 12, "Total spent" headline vs a title2 bold amount.
class _TotalSpent extends StatelessWidget {
  const _TotalSpent(this.amount);
  final String amount;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    return Container(
      key: const Key('spending-total-card'),
      margin: const EdgeInsets.only(bottom: SbSpace.base),
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
      decoration: BoxDecoration(
        color: c.pastelTeal.withAlpha(0x1A),
        border: Border.all(color: c.pastelTeal.withAlpha(0x66)),
        borderRadius: BorderRadius.circular(SbRadius.md),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Total spent',
              style: SbType.headline.style.copyWith(color: c.textPrimary),
            ),
          ),
          Text(
            amount,
            key: const Key('spending-total'),
            // D4 (U4): accent text uses colorScheme.primary for AA contrast.
            style: SbType.title2.style.copyWith(
              fontWeight: FontWeight.w700,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        ],
      ),
    );
  }
}

enum _Extra { saved, taxes }

/// BudgetSpendingExtraBanner.tsx BudgetSpendingExtrasCard: the month's
/// non-zero figures side by side. No "Saved & paid" page exists here, so the
/// card has no chevron (RN: absent onPress → plain statement).
class _ExtrasCard extends StatelessWidget {
  const _ExtrasCard({required this.figures});
  final List<(_Extra, String)> figures;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    return Semantics(
      container: true,
      label:
          'Saved and paid this month: '
          '${figures.map((f) => '${_label(f.$1)} ${f.$2}').join(', ')}',
      excludeSemantics: true,
      child: Container(
        key: const Key('spending-extras-card'),
        margin: const EdgeInsets.only(bottom: SbSpace.base),
        padding: const EdgeInsets.symmetric(
          vertical: SbSpace.smd,
          horizontal: SbSpace.md,
        ),
        decoration: BoxDecoration(
          color: c.backgroundSecondary,
          border: Border.all(color: c.borderColor),
          borderRadius: BorderRadius.circular(SbRadius.md),
        ),
        child: Row(
          children: [
            for (final (kind, value) in figures)
              Expanded(
                child: Column(
                  key: Key('spending-extras-${kind.name}'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(_icon(kind), size: 14, color: _accent(c, kind)),
                        const SizedBox(width: SbSpace.xs),
                        Flexible(
                          child: Text(
                            _label(kind),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SbText.label(context),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: SbSpace.xxs),
                    Text(
                      value,
                      maxLines: 1,
                      style: SbType.headline.style.copyWith(
                        fontWeight: FontWeight.w700,
                        color: _accent(c, kind),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  static String _label(_Extra kind) => switch (kind) {
    _Extra.saved => 'Saved',
    _Extra.taxes => 'Taxes',
  };

  // budgetSpendingExtras.ts icons: pricetag, receipt-outline.
  static IconData _icon(_Extra kind) => switch (kind) {
    _Extra.saved => Icons.sell_outlined,
    _Extra.taxes => Icons.receipt_long_outlined,
  };

  // BudgetSpendingExtraBanner.tsx spendingExtraAccent: success / info.
  static Color _accent(SbColors c, _Extra kind) => switch (kind) {
    _Extra.saved => c.success,
    _Extra.taxes => c.info,
  };
}

/// BudgetSpendingsView.tsx :1989-2045, the "Insurance claims" link. Flutter
/// has no claims ledger screen; the link opens the spending list filtered to
/// claims across every month (NOTES P-U5-3).
class _ClaimsLink extends StatelessWidget {
  const _ClaimsLink({required this.claims, required this.onTap});
  final SpentClaims claims;
  final VoidCallback onTap;

  static const _typeIcons = {
    'health': Icons.medical_services_outlined,
    'pet': Icons.pets_outlined,
    'car': Icons.directions_car_outlined,
    'property': Icons.home_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: SbSpace.base),
      child: Material(
        color: c.backgroundSecondary,
        borderRadius: BorderRadius.circular(SbRadius.lg),
        child: InkWell(
          key: const Key('spending-open-claims'),
          borderRadius: BorderRadius.circular(SbRadius.lg),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(SbSpace.md),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: c.pastelTeal.withAlpha(0x22),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.verified_user_outlined,
                    size: 20,
                    color: c.pastelTeal,
                  ),
                ),
                const SizedBox(width: SbSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Insurance claims',
                        style: SbType.subheadline.style.copyWith(
                          fontWeight: FontWeight.w600,
                          color: c.textPrimary,
                        ),
                      ),
                      if (claims.count == 0)
                        Padding(
                          padding: const EdgeInsets.only(top: SbSpace.xxs),
                          child: Text(
                            'None this month · ${claims.totalCount} in all',
                            key: const Key('spending-claims-none-this-month'),
                            style: SbText.label(context),
                          ),
                        ),
                      if (claims.byType.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: SbSpace.xxs),
                          child: Wrap(
                            spacing: SbSpace.md,
                            children: [
                              for (final MapEntry(key: type, value: count)
                                  in claims.byType.entries)
                                Semantics(
                                  label:
                                      '$count ${claimTypeLabels[type] ?? type} '
                                      'claim${count == 1 ? '' : 's'}',
                                  excludeSemantics: true,
                                  child: Row(
                                    key: Key('spending-claims-type-$type'),
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        _typeIcons[type] ?? Icons.shield,
                                        size: 14,
                                        color: c.textSecondary,
                                      ),
                                      const SizedBox(width: SbSpace.xxs),
                                      Text(
                                        '$count',
                                        style: SbText.label(context),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                if (claims.pendingCount > 0)
                  Container(
                    key: const Key('spending-claims-pending'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: SbSpace.sm,
                      vertical: SbSpace.xxs,
                    ),
                    decoration: BoxDecoration(
                      color: c.warning.withAlpha(0x22),
                      borderRadius: BorderRadius.circular(SbRadius.full),
                    ),
                    child: Text(
                      '${claims.pendingCount} pending',
                      style: SbType.caption1.style.copyWith(
                        fontWeight: FontWeight.w600,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                Icon(Icons.chevron_right, size: 18, color: c.textTertiary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// RN BudgetSpendingsView.tsx `Section`: an uppercase footnote title with an
/// optional "See all ›" link, an optional toolbar, then the rows in one
/// rounded card separated by hairlines.
class SpendingSection extends StatelessWidget {
  const SpendingSection({
    super.key,
    required this.title,
    required this.rows,
    this.sectionKey,
    this.seeAll,
    this.toolbar,
  });

  final String title;
  final List<Widget> rows;
  final Key? sectionKey;
  final VoidCallback? seeAll;
  final Widget? toolbar;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    return Padding(
      key: sectionKey,
      padding: const EdgeInsets.only(bottom: SbSpace.base),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: SbSpace.xs),
                    child: Semantics(
                      header: true,
                      child: Text(
                        title.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SbType.footnote.style.copyWith(
                          fontWeight: FontWeight.w600,
                          color: c.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ),
                if (seeAll != null)
                  TextButton(
                    key: const Key('spending-see-all'),
                    onPressed: seeAll,
                    style: TextButton.styleFrom(
                      foregroundColor: primary,
                      minimumSize: const Size(48, 48),
                      padding: const EdgeInsets.symmetric(
                        horizontal: SbSpace.xs,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'See all',
                          style: SbType.footnote.style.copyWith(
                            fontWeight: FontWeight.w600,
                            color: primary,
                            fontFamily: _appFont(context),
                          ),
                        ),
                        Icon(Icons.chevron_right, size: 16, color: primary),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          ?toolbar,
          ClipRRect(
            borderRadius: BorderRadius.circular(SbRadius.lg),
            child: DecoratedBox(
              decoration: BoxDecoration(color: c.backgroundSecondary),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < rows.length; i++) ...[
                    if (i > 0)
                      Divider(height: sbHairline, color: c.borderColor),
                    rows[i],
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// RN SectionToolbar: Filter and Select pills, primary@8 % fill.
class _Toolbar extends StatelessWidget {
  const _Toolbar({required this.onFilter, required this.onSelect});
  final VoidCallback? onFilter, onSelect;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: SbSpace.sm),
    child: Wrap(
      spacing: SbSpace.sm,
      children: [
        _pill(
          context,
          'Filter',
          Icons.filter_alt_outlined,
          onFilter,
          const Key('spending-filter'),
          'Filter and sort',
        ),
        _pill(
          context,
          'Select',
          Icons.check_circle_outline,
          onSelect,
          const Key('spending-select'),
          'Select',
        ),
      ],
    ),
  );

  Widget _pill(
    BuildContext context,
    String label,
    IconData icon,
    VoidCallback? onTap,
    Key key,
    String semantics,
  ) {
    final primary = Theme.of(context).colorScheme.primary;
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: semantics,
      excludeSemantics: true,
      child: Material(
        color: primary.withAlpha(0x0D),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: ConstrainedBox(
            // 48 pt tap target (AC-UI-01) around RN's 5/10 padded pill.
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 14, color: primary),
                  const SizedBox(width: SbSpace.xs),
                  Text(
                    label,
                    style: SbType.footnote.style.copyWith(
                      fontWeight: FontWeight.w600,
                      color: primary,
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

/// RN renderExpenseItem / renderExpenseBody: teal dot, payee, a wrap of
/// category chip, date, Tax / No tax, claim and # tag chips, and the amount
/// on the right. The whole row opens the editor (RN row press); the tooltip
/// "Edit `payee` on `ISO date`" is the stable test handle (U3).
class SpendingRow extends StatelessWidget {
  const SpendingRow({
    super.key,
    required this.view,
    required this.transaction,
    required this.money,
    required this.onTap,
  });

  final BudgetView view;
  final BudgetEntity transaction;
  final String Function(Money) money;
  final VoidCallback? onTap;

  String _accountName(String? id) =>
      view.accounts.where((a) => a.id == id).firstOrNull?.name ??
      'Unavailable account';

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    final t = transaction;
    final payee = t.fields['payee'] as String?;
    final title = payee ?? _titleCase(t.kind);
    final category = t.kind == 'transfer'
        ? null
        : view.categories.where((x) => x.id == t.categoryId).firstOrNull;
    final missing = t.kind != 'transfer' && category == null;
    final reimbursed = t.isClaim
        ? reimbursedPercent(t.amount.minor, t.reimbursed.minor)
        : null;
    final processed = t.isClaim && claimStatus(t) != ClaimStatus.pending;
    final meta = <Widget>[
      if (category != null) _CategoryChip(category.name),
      if (missing)
        _Pill(
          'No category',
          icon: Icons.error_outline,
          fg: c.warning,
          bg: c.warning.withAlpha(0x33),
          key: const Key('spending-missing-category'),
        ),
      if (t.kind == 'transfer')
        _Pill(
          'To ${_accountName(t.toAccountId)} · Excluded from totals',
          fg: c.textSecondary,
          bg: c.groupedListBackground,
        ),
      Text(formatIsoMonthDay(t.date), style: SbText.label(context)),
      if (t.kind == 'expense')
        t.tax.minor > 0
            ? _Pill('Tax', fg: c.textPrimary, bg: c.warning.withAlpha(0x20))
            : _Pill('No tax', fg: c.textSecondary, bg: c.groupedListBackground),
      if (t.isClaim)
        _Pill(
          'Claim · ${claimTypeLabels[t.claimType] ?? t.claimType}',
          fg: Theme.of(context).colorScheme.primary,
          bg: c.pastelTeal.withAlpha(0x20),
        ),
      if (processed && reimbursed != null)
        _Pill(
          formatReimbursedPercent(reimbursed),
          fg: c.textPrimary,
          bg: c.success.withAlpha(0x20),
        ),
      for (final tag in t.tags)
        _Pill(
          '# $tag',
          fg: Theme.of(context).colorScheme.primary,
          bg: Colors.transparent,
          border: c.pastelTeal,
        ),
    ];
    final amount = money(t.amount);
    return Tooltip(
      message: 'Edit ${payee ?? t.kind} on ${t.date}',
      child: Semantics(
        button: true,
        child: Material(
          color: missing
              ? Color.alphaBlend(
                  c.warning.withAlpha(0x1F),
                  c.backgroundSecondary,
                )
              : c.backgroundSecondary,
          child: InkWell(
            key: ValueKey('spending-row-${t.id}'),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
              child: Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    margin: const EdgeInsets.only(right: SbSpace.md),
                    decoration: BoxDecoration(
                      color: c.pastelTeal,
                      shape: BoxShape.circle,
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SbType.body.style.copyWith(
                            fontWeight: FontWeight.w500,
                            color: c.textPrimary,
                          ),
                        ),
                        const SizedBox(height: SbSpace.xs),
                        Wrap(
                          spacing: SbSpace.sm,
                          runSpacing: SbSpace.xs,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: meta,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: SbSpace.sm),
                  Text(
                    amount,
                    key: ValueKey('spending-amount-${t.id}'),
                    style: SbType.subheadline.style.copyWith(
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.primary,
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

/// RN renderCategoryBadge: category colour@13 % with icon + caption2 name.
/// Flutter categories carry no colour or glyph, so RN's fallbacks apply:
/// pastel teal fill, textSecondary icon and name (NOTES P-U5-4).
class _CategoryChip extends StatelessWidget {
  const _CategoryChip(this.name);
  final String name;

  @override
  Widget build(BuildContext context) {
    final c = SbTheme.of(context);
    return _Pill(
      name,
      icon: Icons.category_outlined,
      fg: c.textSecondary,
      bg: c.pastelTeal.withAlpha(0x22),
      medium: true,
    );
  }
}

/// RN Chip size="sm" / styles.categoryBadge: 8/2 padding, full radius.
class _Pill extends StatelessWidget {
  const _Pill(
    this.label, {
    super.key,
    required this.fg,
    required this.bg,
    this.icon,
    this.border,
    this.medium = false,
  });
  final String label;
  final Color fg, bg;
  final Color? border;
  final IconData? icon;
  final bool medium;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(SbRadius.full),
      border: border == null ? null : Border.all(color: border!),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 14, color: fg),
          const SizedBox(width: SbSpace.xs),
        ],
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SbType.caption2.style.copyWith(
              color: fg,
              fontWeight: medium ? FontWeight.w500 : FontWeight.w400,
            ),
          ),
        ),
      ],
    ),
  );
}

/// The Monthly segment. RN shows recurring monthly payments
/// (getMonthlyOverview: payments card, distribution by category, grouped
/// lists). Flutter has no recurring-payment records, so this is an honest
/// placeholder pointing to Planning (NOTES proposal P-U5-1).
class MonthlyPlaceholder extends StatelessWidget {
  const MonthlyPlaceholder({super.key, required this.monthLabel});
  final String monthLabel;

  @override
  Widget build(BuildContext context) => SbCard(
    key: const Key('spending-monthly-unavailable'),
    variant: SbCardVariant.surface,
    padding: const EdgeInsets.all(SbSpace.lg),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Monthly payments · $monthLabel', style: SbText.label(context)),
        const SizedBox(height: SbSpace.sm),
        Text(
          'Recurring monthly payments are not tracked in this version yet. '
          'Plan the month on the Planning tab.',
          style: SbType.body.style.copyWith(
            color: SbTheme.of(context).textPrimary,
          ),
        ),
      ],
    ),
  );
}

/// RN CornerFab extended "+ Add" (CornerFab.tsx: 56 pt pill, add icon +
/// label, shadow). Deviation D1: RN's pastel gradient with white text is
/// 3.5:1, so the pill is filled with colorScheme.primary / onPrimary (AA).
class SpendingAddFab extends StatelessWidget {
  const SpendingAddFab({super.key, required this.onPressed});
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 56,
      child: FloatingActionButton.extended(
        key: const Key('budget-add-menu'),
        heroTag: 'budget-add-menu',
        tooltip: 'Add a spending',
        onPressed: onPressed,
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        shape: const StadiumBorder(),
        icon: const Icon(Icons.add_circle_outline),
        label: Text(
          'Add',
          style: SbType.headline.style.copyWith(
            color: scheme.onPrimary,
            fontFamily: _appFont(context),
          ),
        ),
      ),
    );
  }
}

/// Button themes set a label style without a family; pin the app text
/// font so the label never falls back (host screenshot showed boxes, U5).
String? _appFont(BuildContext context) =>
    Theme.of(context).textTheme.bodyMedium?.fontFamily;

String _titleCase(String text) =>
    '${text[0].toUpperCase()}${text.substring(1)}';
