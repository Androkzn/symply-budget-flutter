// Sheet form pieces added by slice D2 (AC-UI-PARITY-DIALOGS, pension / wish
// sheets) next to the D1 seam in sheets.dart, which stays untouched:
//   PensionEntrySheet.tsx / PensionBackfillSheet.tsx → [SbSectionLabel],
//     [SbOutlinePillChoice], [SbToggleRow], [SbPreviewRow], [SbSheetButton]
//   AddWishModal.tsx / WishDetailScreen.tsx AddLinkModal → [SbFormLabel],
//     [SbFilledField]
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/sb_theme.dart';
import '../theme/tokens.g.dart';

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
        hintStyle: SbType.body.style.copyWith(color: sb.textTertiary),
        filled: true,
        fillColor: sb.backgroundSecondary,
        isDense: true,
        prefixText: prefix == null ? null : '$prefix ',
        prefixStyle: SbType.body.style.copyWith(color: sb.textSecondary),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: SbSpace.base,
          vertical: SbSpace.md,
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
