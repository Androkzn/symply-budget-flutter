/// Spending tags: free-form labels that cut across categories.
///
/// Port of RN e112797 `src/features/budget/tags.ts`. Tags live on the
/// transaction itself (field `tags`), so they merge with the row's field-level
/// register and need no entity of their own. Every caller agrees on what "the
/// same tag" means because they all go through [tagKey].
///
/// Deviation: RN applies Unicode NFC before trimming (tags.ts:34); Dart core
/// has no normalizer, so composed and decomposed spellings stay distinct here.
library;

/// More than this on one spending stops being a label (tags.ts:22).
const maxTagsPerSpending = 10;

/// Long enough for "Kitchen renovation 2026", short enough for a chip (tags.ts:24).
const maxTagLength = 32;

final _space = RegExp(r'\s+');
final _hash = RegExp(r'^#+\s*');

/// Display form of a typed tag: whitespace collapsed and trimmed, a leading
/// `#` dropped, capped at [maxTagLength] code points (tags.ts:31-39). Empty
/// when nothing usable is left.
String normalizeTagName(Object? raw) {
  if (raw is! String) return '';
  final cleaned = raw.replaceAll(_space, ' ').trim().replaceFirst(_hash, '');
  return String.fromCharCodes(cleaned.runes.take(maxTagLength)).trim();
}

/// Identity of a tag: "Bathroom", "bathroom" and "#bathroom " are one tag.
/// Accents are kept (tags.ts:45-47).
String tagKey(String name) => normalizeTagName(name).toLowerCase();

/// A tag list as stored: each normalised, duplicate keys dropped keeping the
/// first spelling, capped at [maxTagsPerSpending] (tags.ts:54-68).
List<String> normalizeTags(Object? raw) {
  if (raw is! List) return const [];
  final seen = <String>{};
  final out = <String>[];
  for (final value in raw) {
    final name = normalizeTagName(value);
    if (name.isEmpty || !seen.add(name.toLowerCase())) continue;
    out.add(name);
    if (out.length >= maxTagsPerSpending) break;
  }
  return List.unmodifiable(out);
}

/// Whether [value] is a non-empty tag list already in stored form.
bool isStoredTagList(Object? value) {
  if (value is! List || value.isEmpty || value.length > maxTagsPerSpending) {
    return false;
  }
  final keys = <String>{};
  for (final tag in value) {
    if (tag is! String || tag.isEmpty || normalizeTagName(tag) != tag) {
      return false;
    }
    if (!keys.add(tag.toLowerCase())) return false;
  }
  return true;
}

/// Parses a comma-separated tag field into stored form.
List<String> parseTagInput(String input) => normalizeTags(input.split(','));

/// Adds [name] unless present, adopting a known household spelling
/// (tags.ts:84-95).
List<String> addTag(
  List<String> current,
  String name, {
  Map<String, String> known = const {},
}) {
  final clean = normalizeTagName(name);
  if (clean.isEmpty) return List.unmodifiable(current);
  final key = clean.toLowerCase();
  if (current.any((t) => tagKey(t) == key)) return List.unmodifiable(current);
  return normalizeTags([...current, known[key] ?? clean]);
}

/// Removes every tag with the same key as [name] (tags.ts:97-100).
List<String> removeTag(List<String> current, String name) {
  final key = tagKey(name);
  return List.unmodifiable(current.where((t) => tagKey(t) != key));
}
