// Shared sheet primitives (AC-UI-PARITY-DIALOGS seam, slice D1). Ports the RN
// sheet chrome of Symply Budget e112797 so every sheet and form reads alike:
//   src/components/ui/BottomSheet.tsx        → [showSbSheet], [SbSheetScaffold]
//   src/components/common/SheetHeader.tsx    → [SbSheetHeader]
//   src/components/common/OverlaySheetHeader → [SbSheetScaffold] (grabber + header)
//   src/components/ui/DatePickerSheet.tsx    → [showSbDatePicker]
//   BudgetItemFormScreen.tsx field pieces    → [SbFieldLabel], [SbPickerField],
//                                              [SbPillChoice]
//   BudgetAddActionsSheet.tsx AddActionRow   → [SbActionRow]
// Later slices (D2 pension/wish/savings/mortgage, D3 settings/backup/household)
// reuse these instead of AlertDialog / bare showModalBottomSheet.
import 'package:material_ui/material_ui.dart';

import '../theme/sb_theme.dart';

/// RN BottomSheet.tsx:217 (backgroundMain), :305 (modalBackdrop),
/// :531-532 (top corners Sheet.topCornerRadius = 20). Content-sized up to the
/// screen, keyboard-aware through [SbSheetScaffold].
Future<T?> showSbSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  // D4: a sheet that must be answered (RecoveryPhraseSheet's confirm step).
  bool isDismissible = true,
  bool enableDrag = true,
}) {
  final sb = SbTheme.of(context);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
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

// ------------------------------------------------- D4 (settings-area dialogs)
// Slice D4 adds the platform alert RN gets from `Alert.alert(title, message,
// buttons)` (BudgetBackupScreen.tsx:722, BudgetHouseholdEditScreen.tsx:416,
// BudgetHouseholdMembersCard.tsx:180): the native dialog of the platform
// (Material on Android, Cupertino on iOS) with plain text buttons, the cancel
// button first and a `style: 'destructive'` button in the error colour. No
// filled/gradient buttons — RN's alert has none.

/// RN `Alert.alert` button `style` ('cancel' | 'default' | 'destructive').
enum SbAlertStyle { cancel, normal, destructive }

/// One RN `Alert.alert` button: [label] pops the alert with [value].
class SbAlertAction<T> {
  const SbAlertAction({
    required this.label,
    required this.value,
    this.style = SbAlertStyle.normal,
    this.key,
  });
  final String label;
  final T value;
  final SbAlertStyle style;
  final Key? key;
}

/// RN `Alert.alert(title, message, buttons)` as the platform's own alert.
/// Tapping outside cancels (RN Android `cancelable` alerts; iOS has no scrim
/// tap, the Cancel button is the way out), returning null.
Future<T?> showSbAlert<T>({
  required BuildContext context,
  required String title,
  String? message,
  required List<SbAlertAction<T>> actions,
  Key? key,
}) => showAdaptiveDialog<T>(
  context: context,
  barrierDismissible: true,
  builder: (context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog.adaptive(
      key: key,
      title: Text(title),
      content: message == null
          ? null
          : SingleChildScrollView(child: Text(message)),
      actions: [
        for (final action in actions)
          TextButton(
            key: action.key,
            style: TextButton.styleFrom(
              foregroundColor: switch (action.style) {
                SbAlertStyle.destructive => scheme.error,
                _ => scheme.primary,
              },
              // Keep the theme's button font; only the weight follows RN
              // (cancel regular, others semibold).
              textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
                fontWeight: action.style == SbAlertStyle.cancel
                    ? FontWeight.w400
                    : FontWeight.w600,
              ),
            ),
            onPressed: () => Navigator.of(context).pop(action.value),
            child: Text(action.label),
          ),
      ],
    );
  },
);
