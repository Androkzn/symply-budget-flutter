import '../domain/budget.dart';

enum WishStatus { active, achieved, archived }

/// Read model of one wish. Ordering follows the RN reference: `order`
/// ascending, then newest first, then id so merged devices agree exactly.
class Wish {
  Wish._(this.entity, this.entryCount, this.linkCount);
  final BudgetEntity entity;
  final int entryCount, linkCount;
  String get id => entity.id;
  String get title => entity.fields['title'] as String;
  String? get notes => entity.fields['notes'] as String?;
  Money? get estimate => entity.fields['estimate'] == null
      ? null
      : Money.fromJson(entity.fields['estimate']);
  String? get targetDate => entity.fields['targetDate'] as String?;
  WishStatus get status =>
      WishStatus.values.byName(entity.fields['status'] as String);
  int get order => entity.fields['order'] as int;
  int get createdAt => entity.createdAt;
}

class WishEntry {
  WishEntry._(this.entity);
  final BudgetEntity entity;
  String get id => entity.id;
  String get wishId => entity.fields['wishId'] as String;
  bool get isLink => entity.fields['kind'] == 'link';
  String? get body => entity.fields['body'] as String?;
  String? get url => entity.fields['url'] as String?;
  String? get linkTitle => entity.fields['linkTitle'] as String?;
  Money? get price => entity.fields['price'] == null
      ? null
      : Money.fromJson(entity.fields['price']);
  String? get parentId => entity.fields['parentId'] as String?;
  String get createdBy => entity.createdBy;
  int get createdAt => entity.createdAt;
}

class WishBoard {
  WishBoard._(this._wishes, this._entries);
  final List<Wish> _wishes;
  final Map<String, List<WishEntry>> _entries;

  List<Wish> byStatus(WishStatus status) =>
      List.unmodifiable(_wishes.where((w) => w.status == status));
  List<Wish> get active => byStatus(WishStatus.active);
  List<Wish> get achieved => byStatus(WishStatus.achieved);
  List<Wish> get archived => byStatus(WishStatus.archived);
  Wish? wish(String id) {
    for (final w in _wishes) {
      if (w.id == id) return w;
    }
    return null;
  }

  WishEntry? entry(String id) {
    for (final list in _entries.values) {
      for (final e in list) {
        if (e.id == id) return e;
      }
    }
    return null;
  }

  /// Oldest first, like the RN feed. Replies to a missing parent are kept.
  List<WishEntry> entries(String wishId) =>
      List.unmodifiable(_entries[wishId] ?? const []);

  factory WishBoard.from(BudgetView view) {
    final entries = <String, List<WishEntry>>{};
    for (final e in view.of(EntityKind.wishEntry)) {
      if (e.deleted) continue;
      entries
          .putIfAbsent(e.fields['wishId'] as String, () => [])
          .add(WishEntry._(e));
    }
    for (final list in entries.values) {
      list.sort((a, b) {
        final t = a.createdAt.compareTo(b.createdAt);
        return t != 0 ? t : a.id.compareTo(b.id);
      });
    }
    final wishes =
        <Wish>[
          for (final e in view.of(EntityKind.wish))
            if (!e.deleted)
              Wish._(
                e,
                entries[e.id]?.length ?? 0,
                entries[e.id]?.where((x) => x.isLink).length ?? 0,
              ),
        ]..sort((a, b) {
          final o = a.order.compareTo(b.order);
          if (o != 0) return o;
          final t = b.createdAt.compareTo(a.createdAt);
          return t != 0 ? t : a.id.compareTo(b.id);
        });
    // Entries of a deleted/unknown wish are not reachable.
    entries.removeWhere((id, _) => !wishes.any((w) => w.id == id));
    return WishBoard._(wishes, entries);
  }
}
