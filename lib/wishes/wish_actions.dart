import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import 'wish_model.dart';

export 'wish_model.dart';

extension WishActions on BudgetController {
  WishBoard get wishes => WishBoard.from(view);

  Wish _requireWish(String id) =>
      wishes.wish(id) ?? (throw ArgumentError('Wish not found'));

  /// Without a settings record the ledger cannot enforce a currency, so the
  /// action layer pins money to the household currency.
  Money? _checkMoney(Money? m, String field) {
    if (m != null && m.currency != view.currency) {
      throw DomainException([
        ValidationError('validation.currency_mismatch', field),
      ]);
    }
    return m;
  }

  static String? _clean(String? v) {
    final t = v?.trim();
    return t == null || t.isEmpty ? null : t;
  }

  /// New wishes get order 0 (RN); newest-first tie-break puts them on top.
  Future<String> addWish({
    required String title,
    String? notes,
    Money? estimate,
    String? targetDate,
  }) async {
    final id = newId();
    await edit(
      entity: EntityKind.wish,
      id: id,
      fields: {
        'title': title.trim(),
        'notes': ?_clean(notes),
        'estimate': ?_checkMoney(estimate, 'estimate')?.toJson(),
        'targetDate': ?targetDate,
        'status': 'active',
        'order': 0,
      },
    );
    return id;
  }

  /// Sets title/notes/estimate/targetDate; null clears an optional field.
  ///
  /// The op carries only the fields that actually change (SPRING_TRD §3.3
  /// "changed fields only"; RN e112797 packages/local-first/src/projection/
  /// projection.ts:25-27), so two members editing different fields of the
  /// same wish both keep their edit. An edit that changes nothing writes no op.
  Future<void> editWish(
    String id, {
    required String title,
    String? notes,
    Money? estimate,
    String? targetDate,
  }) async {
    final current = _requireWish(id).entity.fields;
    final next = <String, Object?>{
      'title': title.trim(),
      'notes': _clean(notes),
      'estimate': _checkMoney(estimate, 'estimate')?.toJson(),
      'targetDate': targetDate,
    };
    next.removeWhere(
      (key, value) => canonicalJson(value) == canonicalJson(current[key]),
    );
    if (next.isEmpty) return;
    await edit(entity: EntityKind.wish, id: id, fields: next);
  }

  Future<void> setWishStatus(String id, WishStatus status) async {
    _requireWish(id);
    await edit(
      entity: EntityKind.wish,
      id: id,
      fields: {'status': status.name},
    );
  }

  Future<void> completeWish(String id) =>
      setWishStatus(id, WishStatus.achieved);
  Future<void> reopenWish(String id) => setWishStatus(id, WishStatus.active);

  /// Rewrites `order` 0..n-1 for the given active wishes, in that sequence.
  Future<void> reorderWishes(List<String> orderedIds) async {
    final board = wishes;
    if (orderedIds.toSet().length != orderedIds.length ||
        orderedIds.any((id) => board.wish(id) == null)) {
      throw ArgumentError('Unknown or duplicate wish in order');
    }
    for (var i = 0; i < orderedIds.length; i++) {
      if (board.wish(orderedIds[i])!.order == i) continue;
      await edit(
        entity: EntityKind.wish,
        id: orderedIds[i],
        fields: {'order': i},
      );
    }
  }

  /// Moves one active wish by [delta] positions (clamped).
  Future<void> moveWish(String id, int delta) {
    final ids = [for (final w in wishes.active) w.id];
    final from = ids.indexOf(id);
    if (from < 0) throw ArgumentError('Wish is not active');
    final to = (from + delta).clamp(0, ids.length - 1);
    ids.insert(to, ids.removeAt(from));
    return reorderWishes(ids);
  }

  /// Deletes the wish and its feed.
  Future<void> deleteWish(String id) async {
    final board = wishes;
    _requireWish(id);
    for (final entry in board.entries(id)) {
      await edit(entity: EntityKind.wishEntry, id: entry.id, delete: true);
    }
    await edit(entity: EntityKind.wish, id: id, delete: true);
  }

  String? _parent(String wishId, String? parentId) =>
      parentId != null && wishes.entries(wishId).any((e) => e.id == parentId)
      ? parentId
      : null;

  Future<String> addWishNote(String wishId, String body, {String? parentId}) {
    _requireWish(wishId);
    return _addEntry(wishId, {
      'kind': 'note',
      'body': body.trim(),
      'parentId': ?_parent(wishId, parentId),
    });
  }

  Future<String> addWishLink(
    String wishId, {
    required String url,
    String? title,
    Money? price,
    String? parentId,
  }) {
    _requireWish(wishId);
    return _addEntry(wishId, {
      'kind': 'link',
      'url': url.trim(),
      'linkTitle': ?_clean(title),
      'price': ?_checkMoney(price, 'price')?.toJson(),
      'parentId': ?_parent(wishId, parentId),
    });
  }

  Future<String> _addEntry(String wishId, Map<String, Object?> fields) async {
    final id = newId();
    await edit(
      entity: EntityKind.wishEntry,
      id: id,
      fields: {'wishId': wishId, ...fields},
    );
    return id;
  }

  WishEntry _requireEntry(String id) =>
      wishes.entry(id) ?? (throw ArgumentError('Wish entry not found'));

  Future<void> editWishNote(String entryId, String body) async {
    if (_requireEntry(entryId).isLink) throw ArgumentError('Not a note');
    await edit(
      entity: EntityKind.wishEntry,
      id: entryId,
      fields: {'body': body.trim()},
    );
  }

  Future<void> editWishLink(
    String entryId, {
    required String url,
    String? title,
    Money? price,
  }) async {
    if (!_requireEntry(entryId).isLink) throw ArgumentError('Not a link');
    await edit(
      entity: EntityKind.wishEntry,
      id: entryId,
      fields: {
        'url': url.trim(),
        'linkTitle': _clean(title),
        'price': _checkMoney(price, 'price')?.toJson(),
      },
    );
  }

  Future<void> deleteWishEntry(String entryId) async {
    _requireEntry(entryId);
    await edit(entity: EntityKind.wishEntry, id: entryId, delete: true);
  }
}
