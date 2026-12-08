// Shared sheet primitives (AC-UI-PARITY-DIALOGS seam, slice D1). Ports the RN
// sheet chrome of Symply Budget e112797 so every sheet and form reads alike:
//   src/components/ui/BottomSheet.tsx        → [showSbSheet], [SbSheetScaffold]
//   src/components/common/SheetHeader.tsx    → [SbSheetHeader]
//   src/components/common/OverlaySheetHeader → [SbSheetScaffold] (grabber + header)
//   src/components/ui/DatePickerSheet.tsx    → [showSbDatePicker]
//   BudgetItemFormScreen.tsx field pieces    → [SbFieldLabel], [SbPickerField],
//                                              [SbPillChoice]
//   BudgetAddActionsSheet.tsx AddActionRow   → [SbActionRow]
// Slice D2 (pension / wish sheets) adds:
//   PensionEntrySheet.tsx / PensionBackfillSheet.tsx → [SbSectionLabel],
//     [SbOutlinePillChoice], [SbToggleRow], [SbPreviewRow], [SbSheetButton]
//   AddWishModal.tsx / WishDetailScreen.tsx AddLinkModal → [SbFormLabel],
//     [SbFilledField]
// Later slices (D2 pension/wish/savings/mortgage, D3 settings/backup/household)
// reuse these instead of AlertDialog / bare showModalBottomSheet.
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/sb_theme.dart';

/// RN BottomSheet.tsx:217 (backgroundMain), :305 (modalBackdrop),
/// :531-532 (top corners Sheet.topCornerRadius = 20). Content-sized up to the
/// screen, keyboard-aware through [SbSheetScaffold].
Future<T?> showSbSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  final sb = SbTheme.of(context);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: sb.backgroundMain,
    barrierColor: sb.modalBackdrop,
    clipBehavior: Clip.antiAlias,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(SbMetrics.sheetTopRadius),
      ),
    ),
    builder: builder,
  );
}

/// A sheet header action: RN SheetHeader `rightLabel` (SheetHeader.tsx:131-158).
class SbSheetAction {
  const SbSheetAction({
    required this.label,
    required this.onPressed,
    this.loading = false,
    this.key,
  });
  final String label;

  /// Null disables the action (rendered in textSecondary, SheetHeader.tsx:151).
  final VoidCallback? onPressed;

  /// A save in flight: the label becomes a spinner (SheetHeader.tsx:145-146).
  final bool loading;
  final Key? key;
}

/// RN SheetHeader.tsx as BottomSheet.tsx:381-405 configures it: neutral grey
/// ✕ on the left, title centred between equal 60 pt side columns (headline,
/// semibold, up to 2 lines), one text commit on the right, hairline rule below.
class SbSheetHeader extends StatelessWidget {
  const SbSheetHeader({
    super.key,
    required this.title,
    this.onClose,
    this.closeTooltip = 'Close',
    this.closeKey,
    this.action,
  });
  final String title;
  final VoidCallback? onClose;
  final String closeTooltip;
  final Key? closeKey;
  final SbSheetAction? action;

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final accent = Theme.of(context).colorScheme.primary;
    final action = this.action;
    return Container(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: sb.divider, width: sbHairline),
        ),
      ),
      // SheetHeader.tsx:197-198 (Header.paddingHorizontal, Spacing.sm) plus
      // BottomSheet.tsx:592-594 headerRow paddingBottom sm.
      padding: const EdgeInsets.fromLTRB(
        SbMetrics.headerPaddingHorizontal,
        SbSpace.sm,
        SbMetrics.headerPaddingHorizontal,
        SbSpace.sm,
      ),
      child: Row(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: SbMetrics.headerSideColumnWidth,
            ),
            child: Align(
              alignment: Alignment.centerLeft,
              widthFactor: 1,
              child: onClose == null
                  ? const SizedBox.shrink()
                  : IconButton(
                      key: closeKey,
                      tooltip: closeTooltip,
                      onPressed: onClose,
                      // SheetHeader.tsx:188-192 neutral circle,
                      // rgba(118,118,128,.12 / .24), textSecondary glyph.
                      style: IconButton.styleFrom(
                        backgroundColor: Color.fromRGBO(
                          118,
                          118,
                          128,
                          dark ? 0.24 : 0.12,
                        ),
                        foregroundColor: sb.textSecondary,
                        fixedSize: const Size.square(
                          SbMetrics.headerCircleButtonSize,
                        ),
                        minimumSize: const Size.square(
                          SbMetrics.headerCircleButtonSize,
                        ),
                      ),
                      icon: const Icon(Icons.close, size: SbMetrics.iconMd),
                    ),
            ),
          ),
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: SbType.headline.style.copyWith(color: sb.textPrimary),
              ),
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: SbMetrics.headerSideColumnWidth,
            ),
            child: Align(
              alignment: Alignment.centerRight,
              widthFactor: 1,
              child: action == null
                  ? const SizedBox.shrink()
                  : TextButton(
                      key: action.key,
                      onPressed: action.loading ? null : action.onPressed,
                      style: TextButton.styleFrom(
                        foregroundColor: accent,
                        disabledForegroundColor: sb.textSecondary,
                        padding: const EdgeInsets.symmetric(
                          horizontal: SbSpace.xs,
                        ),
                        minimumSize: const Size(48, 48),
                        textStyle: SbType.body.style.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      child: action.loading
                          ? Semantics(
                              label: 'Saving',
                              child: SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: sb.textSecondary,
                                ),
                              ),
                            )
                          : Text(action.label),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The RN sheet body: grabber (BottomSheet.tsx:345-356, 579-586), header
/// ([SbSheetHeader]), then a scrolling body padded Spacing.xl horizontally
/// (:595-601) with Spacing.xl + bottom inset below (:196), lifted above the
/// keyboard.
class SbSheetScaffold extends StatelessWidget {
  const SbSheetScaffold({
    super.key,
    required this.title,
    required this.children,
    this.onClose,
    this.closeTooltip = 'Close',
    this.closeKey,
    this.action,
    this.gap = SbSpace.base,
    this.maxWidth = 560,
  });
  final String title;
  final List<Widget> children;
  final VoidCallback? onClose;
  final String closeTooltip;
  final Key? closeKey;
  final SbSheetAction? action;

  /// Vertical gap between body children (RN body `gap`).
  final double gap;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    final media = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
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
            title: title,
            onClose: onClose ?? () => Navigator.of(context).maybePop(),
            closeTooltip: closeTooltip,
            closeKey: closeKey,
            action: action,
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                SbSpace.xl,
                SbSpace.base,
                SbSpace.xl,
                SbSpace.xl + media.padding.bottom,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxWidth),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < children.length; i++) ...[
                        if (i > 0) SizedBox(height: gap),
                        children[i],
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// RN form field caption above a control: `Typography caption1 textSecondary`
/// (BudgetItemFormScreen.tsx:1461, 1804, 1847; BudgetReturnSheet.tsx:240).
class SbFieldLabel extends StatelessWidget {
  const SbFieldLabel(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Text(
    text,
    style: SbType.caption1.style.copyWith(
      color: SbTheme.of(context).textSecondary,
    ),
  );
}

/// RN pickerButton / dateButton (BudgetItemFormScreen.tsx:1807-1825, styles
/// :2426-2434; BudgetReturnSheet.tsx:243-263): value on the left, calendar
/// glyph on the right, groupedListBackground fill, hairline border, radius 12.
class SbPickerField extends StatelessWidget {
  const SbPickerField({
    super.key,
    required this.value,
    required this.onTap,
    required this.semanticLabel,
    this.icon = Icons.calendar_today_outlined,
  });
  final String value;
  final VoidCallback? onTap;
  final String semanticLabel;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    return Semantics(
      button: true,
      label: semanticLabel,
      excludeSemantics: true,
      child: Material(
        color: sb.groupedListBackground,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SbRadius.md),
          side: BorderSide(color: sb.borderColor, width: sbHairline * 2),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(SbRadius.md),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      value,
                      style: SbType.body.style.copyWith(color: sb.textPrimary),
                    ),
                  ),
                  Icon(
                    icon,
                    size: SbMetrics.iconMd,
                    color: Theme.of(context).colorScheme.primary,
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

/// RN scheduleChip row (BudgetItemFormScreen.tsx:1464-1508, styles
/// :2392-2398): outlined pills, the selected one filled. Fill and label use
/// the AA accent / onPrimary (AC-UI-01) instead of pastel teal + white.
class SbPillChoice<T> extends StatelessWidget {
  const SbPillChoice({
    super.key,
    required this.value,
    required this.choices,
    required this.onChanged,
    this.keyPrefix = 'choice',
  });
  final T value;
  final Map<T, String> choices;
  final ValueChanged<T>? onChanged;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: SbSpace.sm,
      children: [
        for (final MapEntry(:key, value: label) in choices.entries)
          Semantics(
            button: true,
            selected: key == value,
            child: InkWell(
              key: ValueKey('$keyPrefix-$key'),
              borderRadius: BorderRadius.circular(16),
              onTap: onChanged == null ? null : () => onChanged!(key),
              // 48 dp hit area around the 32 pt pill (AC-UI-01).
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Center(
                  widthFactor: 1,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: SbSpace.sm,
                    ),
                    decoration: BoxDecoration(
                      color: key == value ? scheme.primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: scheme.primary, width: 1.5),
                    ),
                    child: Text(
                      label,
                      style: SbType.caption1.style.copyWith(
                        fontWeight: FontWeight.w600,
                        color: key == value ? scheme.onPrimary : scheme.primary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// RN AddActionRow (BudgetAddActionsSheet.tsx:53-101, styles :189-205):
/// tinted 40 pt icon chip, title (subheadline semibold) over a caption1
/// description, trailing chevron, on a backgroundSecondary rounded row.
/// [plain] is the BudgetBulkEditSheet.tsx menuRow (:136-160, :353-365):
/// no row fill, round icon.
class SbActionRow extends StatelessWidget {
  const SbActionRow({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    required this.onTap,
    this.plain = false,
  });
  final IconData icon;
  final String title;
  final String description;
  final VoidCallback? onTap;
  final bool plain;

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final radius = BorderRadius.circular(plain ? SbRadius.md : SbRadius.lg);
    return Semantics(
      button: true,
      label: title,
      hint: description,
      excludeSemantics: true,
      child: Material(
        color: plain ? Colors.transparent : sb.backgroundSecondary,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: plain
                ? const EdgeInsets.symmetric(vertical: SbSpace.md)
                : const EdgeInsets.all(SbSpace.base),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(
                      plain ? 20 : SbRadius.md,
                    ),
                  ),
                  child: Icon(icon, size: SbMetrics.iconMd, color: accent),
                ),
                const SizedBox(width: SbSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: (plain ? SbType.body : SbType.subheadline).style
                            .copyWith(
                              fontWeight: FontWeight.w600,
                              color: sb.textPrimary,
                            ),
                      ),
                      const SizedBox(height: SbSpace.xxs),
                      Text(
                        description,
                        style: SbType.caption1.style.copyWith(
                          color: sb.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!plain)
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
    );
  }
}

/// RN DatePickerSheet.tsx. Android (:61-77) shows the platform date dialog;
/// elsewhere (:84-116) a content-height sheet with the RN header (✕, title,
/// "Done") over a calendar. RN's iOS wheel spinner has no material_ui
/// counterpart, so the calendar grid stands in for it (NOTES).
Future<DateTime?> showSbDatePicker({
  required BuildContext context,
  required DateTime initial,
  DateTime? first,
  DateTime? last,
  String title = 'Select date',
}) async {
  final firstDate = first ?? DateTime(2000);
  final lastDate = last ?? DateTime(2100, 12, 31);
  final start = initial.isBefore(firstDate)
      ? firstDate
      : initial.isAfter(lastDate)
      ? lastDate
      : initial;
  if (Theme.of(context).platform == TargetPlatform.android) {
    return showDatePicker(
      context: context,
      initialDate: start,
      firstDate: firstDate,
      lastDate: lastDate,
      helpText: title,
    );
  }
  var draft = start;
  return showSbSheet<DateTime>(
    context: context,
    builder: (sheet) => StatefulBuilder(
      builder: (sheet, setState) => SbSheetScaffold(
        title: title,
        action: SbSheetAction(
          key: const ValueKey('date-sheet-done'),
          label: 'Done',
          onPressed: () => Navigator.of(sheet).pop(draft),
        ),
        children: [
          CalendarDatePicker(
            initialDate: draft,
            firstDate: firstDate,
            lastDate: lastDate,
            onDateChanged: (date) => setState(() => draft = date),
          ),
        ],
      ),
    ),
  );
}

// ------------------------------------------------- D2 form pieces

/// RN `Typography caption1 semibold textSecondary` section caption above a
/// pill row (PensionEntrySheet.tsx:261-263, :290-292).
class SbSectionLabel extends StatelessWidget {
  const SbSectionLabel(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Text(
    text,
    style: SbType.caption1.style.copyWith(
      fontWeight: FontWeight.w600,
      color: SbTheme.of(context).textSecondary,
    ),
  );
}

/// RN AddWishModal field label: footnote medium textSecondary, uppercase,
/// letterSpacing 0.5 (AddWishModal.tsx:73-75, styles :187).
class SbFormLabel extends StatelessWidget {
  const SbFormLabel(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    style: SbType.footnote.style.copyWith(
      fontWeight: FontWeight.w500,
      letterSpacing: 0.5,
      color: SbTheme.of(context).textSecondary,
    ),
  );
}

/// RN pension pill row (PensionEntrySheet.tsx:247-250, :264-310, styles
/// :268-274): outlined capsules, the selected one tinted surfaceSelected with
/// an accent border and label. Accent is the AA `colorScheme.primary`
/// (AC-UI-01); each pill keeps a 48 dp hit area.
class SbOutlinePillChoice<T> extends StatelessWidget {
  const SbOutlinePillChoice({
    super.key,
    required this.value,
    required this.choices,
    required this.onChanged,
    this.keyPrefix = 'choice',
  });
  final T? value;
  final Map<T, String> choices;
  final ValueChanged<T>? onChanged;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    return Wrap(
      spacing: SbSpace.sm,
      children: [
        for (final MapEntry(:key, value: label) in choices.entries)
          Semantics(
            button: true,
            selected: key == value,
            child: InkWell(
              key: ValueKey('$keyPrefix-$key'),
              borderRadius: BorderRadius.circular(SbRadius.full),
              onTap: onChanged == null ? null : () => onChanged!(key),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Center(
                  widthFactor: 1,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: SbSpace.md,
                      vertical: SbSpace.xs,
                    ),
                    decoration: BoxDecoration(
                      color: key == value
                          ? sb.surfaceSelected
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(SbRadius.full),
                      border: Border.all(
                        color: key == value ? accent : sb.borderColor,
                      ),
                    ),
                    child: Text(
                      label,
                      style: SbType.caption1.style.copyWith(
                        color: key == value ? accent : sb.textPrimary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// RN toggleRow (PensionEntrySheet.tsx:365-379, styles :277-284): caption1
/// semibold title over a caption2 hint, switch on the right.
class SbToggleRow extends StatelessWidget {
  const SbToggleRow({
    super.key,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.switchKey,
  });
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Key? switchKey;

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.only(top: SbSpace.xs),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: SbType.caption1.style.copyWith(
                      fontWeight: FontWeight.w600,
                      color: sb.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: SbType.caption2.style.copyWith(
                      color: sb.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: SbSpace.md),
            Switch(key: switchKey, value: value, onChanged: onChanged),
          ],
        ),
      ),
    );
  }
}

/// RN matchPreview (PensionEntrySheet.tsx:348-360, styles :285-293): bordered
/// row, caption1 label left, caption1 semibold accent value right.
class SbPreviewRow extends StatelessWidget {
  const SbPreviewRow({
    super.key,
    required this.label,
    required this.value,
    this.valueKey,
  });
  final String label;
  final String value;
  final Key? valueKey;

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SbSpace.md,
        vertical: SbSpace.sm,
      ),
      decoration: BoxDecoration(
        border: Border.all(color: sb.borderColor),
        borderRadius: BorderRadius.circular(SbRadius.md),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: SbType.caption1.style.copyWith(color: sb.textSecondary),
            ),
          ),
          Text(
            value,
            key: valueKey,
            style: SbType.caption1.style.copyWith(
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        ],
      ),
    );
  }
}

/// RN `Button variant=primary fullWidth` at the foot of a sheet body
/// (PensionEntrySheet.tsx:430-437 "Saving…" while busy; AddWishModal.tsx:157-168).
class SbSheetButton extends StatelessWidget {
  const SbSheetButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.busy = false,
    this.busyLabel = 'Saving…',
  });
  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final String busyLabel;

  @override
  Widget build(BuildContext context) => FilledButton(
    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
    onPressed: busy ? null : onPressed,
    child: Text(busy ? busyLabel : label),
  );
}

/// RN sheet text input (AddWishModal.tsx:76-99, styles :209-218; AddLinkModal
/// WishDetailScreen.tsx:805-838, styles linkInput): backgroundSecondary fill,
/// hairline divider border, radius md, body text, placeholder textTertiary,
/// optional leading `$` for money (costRow / priceRow).
class SbFilledField extends StatelessWidget {
  const SbFilledField({
    super.key,
    required this.controller,
    required this.hint,
    this.fieldKey,
    this.prefix,
    this.minLines,
    this.maxLines = 1,
    this.keyboardType,
    this.validator,
    this.enabled = true,
    this.autofocus = false,
    this.inputFormatters,
  });
  final TextEditingController controller;
  final String hint;
  final Key? fieldKey;
  final String? prefix;
  final int? minLines;
  final int? maxLines;
  final TextInputType? keyboardType;
  final FormFieldValidator<String>? validator;
  final bool enabled;
  final bool autofocus;
  final List<TextInputFormatter>? inputFormatters;

  @override
  Widget build(BuildContext context) {
    final sb = SbTheme.of(context);
    OutlineInputBorder border(Color c, [double w = sbHairline * 2]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(SbRadius.md),
          borderSide: BorderSide(color: c, width: w),
        );
    return TextFormField(
      key: fieldKey,
      controller: controller,
      enabled: enabled,
      autofocus: autofocus,
      minLines: minLines,
      maxLines: maxLines,
      keyboardType: keyboardType,
      validator: validator,
      inputFormatters: inputFormatters,
      style: SbType.body.style.copyWith(color: sb.textPrimary),
      decoration: InputDecoration(
        hintText: hint,
        // AC-UI-01: RN placeholder textTertiary fails AA; textSecondary.
        hintStyle: SbType.body.style.copyWith(color: sb.textSecondary),
        filled: true,
        fillColor: sb.backgroundSecondary,
        isDense: true,
        // 48 dp target (AC-UI-01; RN costRow minHeight 48, AddWishModal.tsx:430).
        constraints: const BoxConstraints(minHeight: 48),
        // RN costRow / priceRow show the `$` at all times (not only while
        // focused, as Material prefixText does).
        prefixIcon: prefix == null
            ? null
            : Padding(
                padding: const EdgeInsets.only(
                  left: SbSpace.base,
                  right: SbSpace.xs,
                ),
                child: Text(
                  prefix!,
                  style: SbType.body.style.copyWith(color: sb.textSecondary),
                ),
              ),
        prefixIconConstraints: const BoxConstraints(),
        contentPadding: EdgeInsets.fromLTRB(
          prefix == null ? SbSpace.base : 0,
          SbSpace.md,
          SbSpace.base,
          SbSpace.md,
        ),
        border: border(sb.divider),
        enabledBorder: border(sb.divider),
        disabledBorder: border(sb.divider),
        focusedBorder: border(Theme.of(context).colorScheme.primary, 1.5),
        errorBorder: border(Theme.of(context).colorScheme.error),
        focusedErrorBorder: border(Theme.of(context).colorScheme.error, 1.5),
      ),
    );
  }
}
