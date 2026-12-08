// Port of the RN transaction editor's Category picker row and its "Select
// category" search modal (Symply Budget e112797
// src/screens/budget/BudgetItemFormScreen.tsx:1845-1880 row, :2041-2190 modal,
// styles :2331-2392, filter :889-895). AC-UI-PARITY-DIALOGS D3.
import 'package:material_ui/material_ui.dart';

import '../theme/sb_theme.dart';
import '../ui_kit/sheets.dart';

/// Caption "Category" + picker row with the category's icon chip and name,
/// or "Select category" in textSecondary, and a chevron (:1845-1880). A form
/// field so the editor's "Choose category." validation still shows.
class CategoryPickerField extends FormField<String> {
  CategoryPickerField({
    super.key,
    required Map<String, String> categories,
    required String? value,
    required ValueChanged<String> onChanged,
    bool enabled = true,
    Widget label = const SbFieldLabel('Category'),
    Key pickerKey = const ValueKey('budget-item-category-picker'),
    String? Function(String?)? validator,
  }) : super(
         initialValue: categories.containsKey(value) ? value : null,
         validator: validator ?? (v) => v == null ? 'Choose category.' : null,
         builder: (state) {
           final context = state.context;
           final sb = SbTheme.of(context);
           final primary = Theme.of(context).colorScheme.primary;
           final name = categories[state.value];
           Future<void> pick() async {
             final id = await showCategoryPicker(
               context: context,
               categories: categories,
               selected: state.value,
             );
             if (id == null) return;
             state.didChange(id);
             onChanged(id);
           }

           return Column(
             crossAxisAlignment: CrossAxisAlignment.stretch,
             children: [
               label,
               const SizedBox(height: SbSpace.xs),
               Semantics(
                 button: true,
                 label: name == null ? 'Select category' : 'Category, $name',
                 excludeSemantics: true,
                 child: Material(
                   color: sb.groupedListBackground,
                   shape: RoundedRectangleBorder(
                     borderRadius: BorderRadius.circular(SbRadius.md),
                     side: BorderSide(
                       color: state.hasError
                           ? Theme.of(context).colorScheme.error
                           : sb.borderColor,
                       width: sbHairline * 2,
                     ),
                   ),
                   child: InkWell(
                     key: pickerKey,
                     borderRadius: BorderRadius.circular(SbRadius.md),
                     onTap: enabled ? pick : null,
                     child: ConstrainedBox(
                       constraints: const BoxConstraints(minHeight: 48),
                       child: Padding(
                         padding: const EdgeInsets.symmetric(
                           horizontal: 14,
                           vertical: 12,
                         ),
                         child: Row(
                           children: [
                             if (name != null) ...[
                               _CategoryIcon(color: primary),
                               const SizedBox(width: SbSpace.md),
                             ],
                             Expanded(
                               child: Text(
                                 name ?? 'Select category',
                                 style: SbType.body.style.copyWith(
                                   color: name == null
                                       ? sb.textSecondary
                                       : sb.textPrimary,
                                 ),
                               ),
                             ),
                             if (enabled)
                               Icon(
                                 Icons.chevron_right,
                                 size: SbMetrics.iconMd,
                                 color: sb.textTertiary,
                               ),
                           ],
                         ),
                       ),
                     ),
                   ),
                 ),
               ),
               if (state.errorText != null)
                 Padding(
                   padding: const EdgeInsets.only(top: SbSpace.xs, left: 14),
                   child: Text(
                     state.errorText!,
                     style: SbType.caption1.style.copyWith(
                       color: Theme.of(context).colorScheme.error,
                     ),
                   ),
                 ),
             ],
           );
         },
       );
}

/// The "Select category" modal: 90 % tall sheet, OverlaySheetHeader,
/// search row, one row per category (36 pt icon circle, body name, primary
/// check on the selected one, surfaceSelected fill), "No categories found".
/// Returns the picked id; closing returns null.
Future<String?> showCategoryPicker({
  required BuildContext context,
  required Map<String, String> categories,
  String? selected,
}) => showSbSheet<String>(
  context: context,
  builder: (_) =>
      _CategoryPickerSheet(categories: categories, selected: selected),
);

class _CategoryPickerSheet extends StatefulWidget {
  const _CategoryPickerSheet({required this.categories, this.selected});
  final Map<String, String> categories;
  final String? selected;

  @override
  State<_CategoryPickerSheet> createState() => _CategoryPickerSheetState();
}

class _CategoryPickerSheetState extends State<_CategoryPickerSheet> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final media = MediaQuery.of(context);
    final q = _query.text.trim().toLowerCase();
    final shown = [
      for (final MapEntry(:key, :value) in widget.categories.entries)
        if (value.toLowerCase().contains(q)) (id: key, name: value),
    ];
    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: SizedBox(
        key: const ValueKey('budget-item-category-sheet'),
        // styles.categoryModalSheet height 90 % (:2331-2336).
        height: media.size.height * 0.9 - media.viewInsets.bottom,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: SbSpace.md),
              child: Center(
                child: Container(
                  width: SbMetrics.sheetHandleWidth,
                  height: SbMetrics.sheetHandleHeight,
                  decoration: BoxDecoration(
                    color: sb.textTertiary,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
            SbSheetHeader(
              title: 'Select category',
              closeKey: const ValueKey('budget-item-category-close'),
              onClose: () => Navigator.of(context).maybePop(),
            ),
            // styles.searchContainer (:2351-2363): backgroundSecondary row,
            // search glyph textTertiary, clear button while typing.
            Container(
              decoration: BoxDecoration(
                color: sb.backgroundSecondary,
                border: Border(
                  bottom: BorderSide(color: sb.borderColor, width: sbHairline),
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: SbSpace.md),
              child: Row(
                children: [
                  Icon(Icons.search, size: 18, color: sb.textTertiary),
                  const SizedBox(width: SbSpace.sm),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('budget-item-category-search'),
                      controller: _query,
                      autofocus: false,
                      style: SbType.body.style.copyWith(
                        fontSize: 16,
                        color: sb.textPrimary,
                      ),
                      decoration: InputDecoration(
                        hintText: 'Search categories',
                        hintStyle: TextStyle(color: sb.textTertiary),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        filled: false,
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  if (_query.text.isNotEmpty)
                    IconButton(
                      tooltip: 'Clear search',
                      icon: Icon(
                        Icons.cancel,
                        size: 18,
                        color: sb.textTertiary,
                      ),
                      onPressed: () => setState(_query.clear),
                    ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: EdgeInsets.only(bottom: media.padding.bottom),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.manual,
                children: [
                  for (final c in shown)
                    _option(sb, primary, c.id, c.name, c.id == widget.selected),
                  if (shown.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(SbSpace.base),
                      child: Text(
                        'No categories found',
                        textAlign: TextAlign.center,
                        style: SbType.body.style.copyWith(
                          color: sb.textSecondary,
                        ),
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

  /// styles.categoryOption (:2367-2392): padding 14/12, hairline divider,
  /// icon circle + body name, check on the active row.
  Widget _option(
    SbColors sb,
    Color primary,
    String id,
    String name,
    bool active,
  ) => Material(
    color: active ? sb.surfaceSelected : Colors.transparent,
    child: InkWell(
      key: ValueKey('budget-item-category-$id'),
      onTap: () => Navigator.of(context).pop(id),
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: sb.divider, width: sbHairline),
          ),
        ),
        child: Row(
          children: [
            _CategoryIcon(color: primary),
            const SizedBox(width: SbSpace.md),
            Expanded(
              child: Text(
                name,
                style: SbType.body.style.copyWith(color: sb.textPrimary),
              ),
            ),
            if (active)
              Icon(
                Icons.check,
                size: SbMetrics.iconMd,
                color: primary,
                semanticLabel: 'Selected',
              ),
          ],
        ),
      ),
    ),
  );
}

/// styles.categoryOptionIcon (:2381-2387): 36 pt circle, colour@13 %.
/// Flutter categories carry no colour or glyph → RN fallback colors.primary.
class _CategoryIcon extends StatelessWidget {
  const _CategoryIcon({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 36,
    height: 36,
    decoration: BoxDecoration(
      color: color.withAlpha(0x22),
      shape: BoxShape.circle,
    ),
    child: Icon(Icons.category_outlined, size: 20, color: color),
  );
}
