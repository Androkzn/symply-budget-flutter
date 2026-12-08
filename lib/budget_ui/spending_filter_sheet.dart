// Port of RN e112797 src/screens/budget/BudgetSpendingFilterSheet.tsx — the
// "Filter spending" sheet the Spent list's Filter pill opens
// (BudgetSpendingsView.tsx:1652-1656, :2086-2097). AC-UI-PARITY-DIALOGS D3.
import 'package:material_ui/material_ui.dart';

import '../domain/spending.dart';
import '../theme/sb_theme.dart';
import '../ui_kit/sheets.dart';

/// One pill of the CATEGORY / TAGS / INSURANCE CLAIMS groups
/// (SpendingCategoryOption / SpendingTagOption / SpendingClaimOption, :28-52).
typedef SpendingFilterOption = ({String id, String name, int count});

/// Opens the sheet over the list. Every change is applied live through
/// [onChange] (:1-7); picking a sort, category, tag or claim also closes it
/// (:83-110), typing a search keeps it open, the header "Reset" action
/// clears the filter (:120-127).
Future<void> showSpendingFilterSheet({
  required BuildContext context,
  required SpendingFilter filter,
  required ValueChanged<SpendingFilter> onChange,
  required List<SpendingFilterOption> categories,
  required List<SpendingFilterOption> tags,
  required List<SpendingFilterOption> claims,
  required int Function(SpendingFilter) matching,
  required int total,
  bool allMonths = false,
  ValueChanged<bool>? onAllMonths,
}) => showSbSheet<void>(
  context: context,
  builder: (_) => SpendingFilterSheet(
    filter: filter,
    onChange: onChange,
    categories: categories,
    tags: tags,
    claims: claims,
    matching: matching,
    total: total,
    allMonths: allMonths,
    onAllMonths: onAllMonths,
  ),
);

class SpendingFilterSheet extends StatefulWidget {
  const SpendingFilterSheet({
    super.key,
    required this.filter,
    required this.onChange,
    required this.categories,
    required this.tags,
    required this.claims,
    required this.matching,
    required this.total,
    this.allMonths = false,
    this.onAllMonths,
  });

  final SpendingFilter filter;
  final ValueChanged<SpendingFilter> onChange;
  final List<SpendingFilterOption> categories, tags, claims;
  final int Function(SpendingFilter) matching;
  final int total;

  /// Flutter-only month scope (the claims link opens the list across every
  /// month); not part of the RN sheet, see NOTES D3.
  final bool allMonths;
  final ValueChanged<bool>? onAllMonths;

  @override
  State<SpendingFilterSheet> createState() => _SpendingFilterSheetState();
}

class _SpendingFilterSheetState extends State<SpendingFilterSheet> {
  late var _filter = widget.filter;
  late final _query = TextEditingController(text: widget.filter.query);

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _set(SpendingFilter next) {
    setState(() => _filter = next);
    widget.onChange(next);
  }

  void _pickAndClose(SpendingFilter next) {
    _set(next);
    Navigator.of(context).maybePop();
  }

  static Set<String> _toggled(Set<String> set, String value) =>
      set.contains(value) ? ({...set}..remove(value)) : {...set, value};

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final active = activeFilterCount(_filter) > 0;
    return SbSheetScaffold(
      key: const ValueKey('spending-filter-sheet'),
      title: 'Filter spending',
      closeKey: const ValueKey('spending-filter-close'),
      action: SbSheetAction(
        key: const ValueKey('spending-filter-reset'),
        label: 'Reset',
        onPressed: active
            ? () {
                _query.clear();
                _set(const SpendingFilter());
              }
            : null,
      ),
      children: [
        // RN SearchBar (:130-137).
        TextField(
          key: const ValueKey('spending-search'),
          controller: _query,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: 'Search by name, store, category or tag',
            prefixIcon: Icon(Icons.search, color: sb.textSecondary),
            filled: true,
            fillColor: sb.backgroundSecondary,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(SbRadius.md),
              borderSide: BorderSide.none,
            ),
          ),
          onChanged: (query) => _set(_filter.copyWith(query: query)),
        ),
        _group(sb, 'SORT BY', [
          SbPillChoice<SpendingSort>(
            keyPrefix: 'spending-sort',
            value: _filter.sort,
            choices: spendingSortLabels,
            onChanged: (sort) => _pickAndClose(_filter.copyWith(sort: sort)),
          ),
        ]),
        if (widget.onAllMonths != null)
          _group(sb, 'MONTHS', [
            SbPillChoice<bool>(
              keyPrefix: 'spending-months',
              value: widget.allMonths,
              choices: const {false: 'This month', true: 'All months'},
              onChanged: (all) {
                widget.onAllMonths!(all);
                Navigator.of(context).maybePop();
              },
            ),
          ]),
        if (widget.categories.isNotEmpty)
          _group(sb, 'CATEGORY', [
            for (final o in widget.categories)
              _FilterPill(
                key: ValueKey('spending-filter-category-${o.id}'),
                option: o,
                selected: _filter.categoryIds.contains(o.id),
                // :169-172 — "No category" amber with an alert glyph; named
                // categories carry no colour in Flutter, so primary (AC-UI-01).
                tint: o.id == uncategorizedKey ? sb.warning : primary,
                icon: o.id == uncategorizedKey
                    ? Icons.error_outline
                    : Icons.category_outlined,
                semantics:
                    '${o.name}, ${o.count} spending'
                    '${o.count == 1 ? '' : 's'}',
                onTap: () => _pickAndClose(
                  _filter.copyWith(
                    categoryIds: _toggled(_filter.categoryIds, o.id),
                  ),
                ),
              ),
          ]),
        if (widget.claims.isNotEmpty)
          _group(sb, 'INSURANCE CLAIMS', [
            for (final o in widget.claims)
              _FilterPill(
                key: ValueKey('spending-filter-claim-${o.id}'),
                option: o,
                selected: _filter.claimTypes.contains(o.id),
                tint: primary,
                icon: Icons.shield_outlined,
                semantics: '${o.name} claims, ${o.count}',
                onTap: () => _pickAndClose(
                  _filter.copyWith(
                    claimTypes: _toggled(_filter.claimTypes, o.id),
                  ),
                ),
              ),
          ]),
        if (widget.tags.isNotEmpty)
          _group(sb, 'TAGS', [
            for (final o in widget.tags)
              _FilterPill(
                key: ValueKey('spending-filter-tag-${o.id}'),
                option: o,
                selected: _filter.tagKeys.contains(o.id),
                tint: primary,
                icon: Icons.sell_outlined,
                semantics:
                    'Tag ${o.name}, ${o.count} spending'
                    '${o.count == 1 ? '' : 's'}',
                onTap: () => _pickAndClose(
                  _filter.copyWith(tagKeys: _toggled(_filter.tagKeys, o.id)),
                ),
              ),
          ]),
        // :289-296.
        Text(
          active
              ? 'Showing ${widget.matching(_filter)} of ${widget.total}'
              : '${widget.total} spendings this month',
          key: const ValueKey('spending-filter-matching'),
          textAlign: TextAlign.center,
          style: SbType.caption1.style.copyWith(color: sb.textSecondary),
        ),
      ],
    );
  }

  /// RN group: footnote semibold textSecondary caps label over a wrap of
  /// chips, gap sm (:139-143, :304-305).
  Widget _group(SbColors sb, String label, List<Widget> chips) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: SbType.footnote.style.copyWith(
          fontWeight: FontWeight.w600,
          color: sb.textSecondary,
        ),
      ),
      const SizedBox(height: SbSpace.sm),
      Wrap(spacing: SbSpace.sm, runSpacing: SbSpace.xs, children: chips),
    ],
  );
}

/// RN styles.categoryPill (:306-315): full radius, 1 pt border, padding
/// 6/12, glyph 16 + subheadline semibold name + caption1 count; unselected
/// tint@12 % fill and tint@33 % border, selected solid tint (:183-185).
class _FilterPill extends StatelessWidget {
  const _FilterPill({
    super.key,
    required this.option,
    required this.selected,
    required this.tint,
    required this.icon,
    required this.semantics,
    required this.onTap,
  });
  final SpendingFilterOption option;
  final bool selected;
  final Color tint;
  final IconData icon;
  final String semantics;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    // White on the solid tint as in RN, black where white would fail AA
    // (the amber "No category" pill).
    final onTint = ThemeData.estimateBrightnessForColor(tint) == Brightness.dark
        ? Colors.white
        : Colors.black;
    final fg = selected ? onTint : tint;
    // Unselected names stay readable: amber text on a light fill is < 3:1.
    final label = selected
        ? onTint
        : (tint == sb.warning ? sb.textPrimary : tint);
    return Semantics(
      button: true,
      selected: selected,
      label: semantics,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(SbRadius.full),
        onTap: onTap,
        // 48 dp hit area around the 32 pt pill (AC-UI-01).
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Center(
            widthFactor: 1,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: SbSpace.md,
                vertical: SbSpace.xs + 2,
              ),
              decoration: BoxDecoration(
                color: selected ? tint : tint.withAlpha(0x1F),
                borderRadius: BorderRadius.circular(SbRadius.full),
                border: Border.all(
                  color: selected ? tint : tint.withAlpha(0x55),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 16, color: fg),
                  const SizedBox(width: SbSpace.xs),
                  Flexible(
                    child: Text(
                      option.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SbType.subheadline.style.copyWith(
                        fontWeight: FontWeight.w600,
                        color: label,
                      ),
                    ),
                  ),
                  const SizedBox(width: SbSpace.xs),
                  Text(
                    '${option.count}',
                    style: SbType.caption1.style.copyWith(
                      color: selected ? onTint : sb.textSecondary,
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
