// SB-AI-2: draft -> review -> confirm. The draft lives only in memory here:
// RN keeps it in a module variable (src/features/chat/receiptDraftStore.ts:18
// `let pending`, one-shot `takePendingReceiptDraft` :24-28) and the scan
// screen's React state, never in storage, so a killed app loses it and the
// ledger is untouched. Nothing below writes before [ReceiptDraftSession.confirm].
import 'package:flutter/foundation.dart';

import '../../domain/budget.dart';
import '../../domain/budget_controller.dart';
import '../../savings/savings_model.dart' show seededUuid;
import '../ai_entitlement.dart';
import 'receipt_currency.dart';
import 'receipt_draft.dart';
import 'receipt_extractor.dart';

enum ReceiptSessionState {
  idle,
  extracting,
  review,
  confirming,
  confirmed,
  cancelled,
  denied,
  failed,
}

/// A confirm that cannot proceed; the draft stays as it was.
class ReceiptConfirmException implements Exception {
  const ReceiptConfirmException(this.code);
  final String code;
  @override
  String toString() => 'ReceiptConfirmException($code)';
}

class ReceiptConfirmResult {
  const ReceiptConfirmResult({required this.written, required this.skipped});

  /// Expenses added by this confirm.
  final int written;

  /// Rows that already existed from an earlier confirm of the same job.
  final int skipped;
}

class ReceiptDraftSession extends ChangeNotifier {
  ReceiptDraftSession({
    required this.controller,
    required this.extractor,
    required this.gate,
    String? jobId,
  }) : jobId = jobId ?? controller.newId();

  final BudgetController controller;
  final ReceiptExtractor extractor;

  /// Re-evaluated at every scan (RN AIAccessGate.tsx:40; fail closed).
  final AiGateDecision Function() gate;

  /// Names the confirm so a retry or double tap derives the same row ids.
  final String jobId;

  ReceiptSessionState _state = ReceiptSessionState.idle;
  ReceiptDraft? _draft;
  AiDenial? _denial;
  Object? _error;
  int _scanToken = 0;
  ReceiptConfirmResult? _result;
  Future<ReceiptConfirmResult>? _confirmRun;

  ReceiptSessionState get state => _state;
  ReceiptDraft? get draft => _draft;
  AiDenial? get denial => _denial;
  Object? get error => _error;
  ReceiptConfirmResult? get result => _result;

  void _set(ReceiptSessionState s) {
    _state = s;
    notifyListeners();
  }

  List<ReceiptCategory> get _categories => [
    for (final c in controller.view.categories)
      if (!c.archived) ReceiptCategory(c.id, c.name),
  ];

  /// Gate first, then the extractor; the result is a draft in memory only.
  /// A denial never calls the extractor; an extractor error leaves no draft.
  Future<void> scan(ReceiptImage image) async {
    if (_state == ReceiptSessionState.extracting ||
        _state == ReceiptSessionState.confirming ||
        _state == ReceiptSessionState.confirmed) {
      return;
    }
    final decision = gate();
    if (!decision.allowed) {
      _draft = null;
      _denial = decision.reason;
      _set(ReceiptSessionState.denied);
      return;
    }
    final token = ++_scanToken;
    _denial = null;
    _error = null;
    _draft = null;
    _set(ReceiptSessionState.extracting);
    try {
      final raw = await extractor.extract(image);
      if (token != _scanToken) return; // cancelled while extracting
      final draft = buildReceiptDraft(
        raw,
        _categories,
        today: controller.today,
      );
      if (draft.items.isEmpty) {
        _error = const ReceiptConfirmException('nothing_extracted');
        _set(ReceiptSessionState.failed);
        return;
      }
      _draft = draft;
      _set(ReceiptSessionState.review);
    } catch (e) {
      if (token != _scanToken) return;
      _draft = null;
      _error = e;
      _set(ReceiptSessionState.failed);
    }
  }

  // ------------------------------------------------------------------ edit

  void _requireReview() {
    if (_state != ReceiptSessionState.review || _draft == null) {
      throw StateError('No receipt draft is open for review');
    }
  }

  void setVendor(String vendor) {
    _requireReview();
    _draft = _draft!.copyWith(vendor: vendor);
    notifyListeners();
  }

  void setDate(String date) {
    _requireReview();
    _draft = _draft!.copyWith(purchaseDate: date);
    notifyListeners();
  }

  void updateItem(
    int index, {
    String? name,
    int? amount,
    int? saved,
    int? tax,
    Object? categoryId = _same,
    Object? categoryName = _same,
    bool? include,
  }) {
    _requireReview();
    final items = [..._draft!.items];
    final item = items[index];
    items[index] = item.copyWith(
      name: name,
      amount: amount,
      saved: saved,
      tax: tax,
      categoryId: identical(categoryId, _same)
          ? item.categoryId
          : categoryId as String?,
      categoryName: identical(categoryName, _same)
          ? item.categoryName
          : categoryName as String?,
      include: include,
    );
    _draft = _draft!.copyWith(items: List.unmodifiable(items));
    notifyListeners();
  }

  void removeItem(int index) {
    _requireReview();
    final items = [..._draft!.items]..removeAt(index);
    _draft = _draft!.copyWith(items: List.unmodifiable(items));
    notifyListeners();
  }

  // --------------------------------------------------------------- cancel

  /// Cancel and back both land here: the draft is dropped, nothing is written
  /// (RN `navigation.goBack()` with no save, BudgetReceiptScanScreen.tsx:1249).
  void cancel() {
    if (_state == ReceiptSessionState.confirmed ||
        _state == ReceiptSessionState.confirming) {
      return; // a write is in flight or done; cancelling cannot undo it
    }
    _scanToken++; // discards an extraction still in flight
    _draft = null;
    _error = null;
    _set(ReceiptSessionState.cancelled);
  }

  // -------------------------------------------------------------- confirm

  /// Writes every included, valid line as one expense through ONE
  /// `editBatch` (RN `addExpensesBulk`, BudgetReceiptScanScreen.tsx:1043).
  /// Idempotent: a second call (double tap) shares the first call's result;
  /// row ids derive from [jobId], so even a fresh session replaying the same
  /// job writes nothing twice. Every row is validated before the write.
  ///
  /// A receipt in a currency other than the budget's needs [exchangeRate] (the
  /// member's typed rate; no rate service exists in the contract): the lines
  /// are converted once here, from the printed figures. Without one it is
  /// rejected (`exchange_rate_required`).
  Future<ReceiptConfirmResult> confirm({
    String? accountId,
    ExchangeRate? exchangeRate,
  }) {
    final running = _confirmRun;
    if (running != null) return running;
    final done = _result;
    if (done != null) return Future.value(done);
    if (_state != ReceiptSessionState.review || _draft == null) {
      return Future.error(StateError('No receipt draft is open for review'));
    }
    final run = _confirm(accountId, exchangeRate);
    _confirmRun = run;
    run.then(
      (_) {},
      onError: (_) {
        // A rejected confirm wrote nothing: the draft stays editable.
        if (identical(_confirmRun, run)) _confirmRun = null;
        if (_state == ReceiptSessionState.confirming) {
          _set(ReceiptSessionState.review);
        }
      },
    );
    return run;
  }

  Future<ReceiptConfirmResult> _confirm(
    String? accountId,
    ExchangeRate? exchangeRate,
  ) async {
    var draft = _draft!;
    final currency = controller.view.currency;
    final account =
        accountId ??
        controller.view.accounts
            .where((a) => !a.archived)
            .map((a) => a.id)
            .firstOrNull;
    if (account == null ||
        !controller.view.accounts.any((a) => a.id == account && !a.archived)) {
      throw const ReceiptConfirmException('account_required');
    }
    final foreign = draft.receiptCurrency;
    if (needsConversion(foreign, currency)) {
      // RN blocks Save without a rate (BudgetReceiptScanScreen.tsx:1146-1155).
      if (exchangeRate == null) {
        throw const ReceiptConfirmException('exchange_rate_required');
      }
      draft = convertReceiptDraft(
        draft,
        exchangeRate,
        to: currency,
        exponents: Money.exponents,
      );
    }
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(draft.purchaseDate)) {
      throw const ReceiptConfirmException('invalid_date');
    }
    final rows = [
      for (final (i, item) in draft.items.indexed)
        if (item.include && item.name.trim().isNotEmpty && item.amount > 0)
          (i, item),
    ];
    if (rows.isEmpty) throw const ReceiptConfirmException('nothing_to_add');
    final categories = {
      for (final c in controller.view.categories)
        if (!c.archived) c.id,
    };
    final writes = <BudgetEdit>[];
    final errors = <ValidationError>[];
    for (final (i, item) in rows) {
      final categoryId = item.categoryId ?? draft.categoryId;
      if (categoryId == null || !categories.contains(categoryId)) {
        throw const ReceiptConfirmException('category_required');
      }
      final id = seededUuid('receipt-draft|$jobId|$i');
      Money money(int minor) => Money(minor, currency: currency);
      final tax = item.tax > item.amount ? item.amount : item.tax;
      final detail = expenseDetailFields(
        amount: money(item.amount),
        saved: money(item.saved),
        tax: money(tax),
      );
      final fields = <String, Object?>{
        'kind': 'expense',
        'amount': money(item.amount).toJson(),
        'date': item.date ?? draft.purchaseDate,
        'accountId': account,
        'categoryId': categoryId,
        'payee': draft.vendor.trim().isEmpty ? 'Other' : draft.vendor.trim(),
        'note': item.name.trim(),
        for (final e in detail.entries)
          if (e.value != null) e.key: e.value,
      };
      errors.addAll(
        validateEntityData(EntityKind.transaction, fields, currency: currency),
      );
      errors.addAll(validateSpendingWrite(fields));
      writes.add((
        entity: EntityKind.transaction,
        id: id,
        fields: fields,
        delete: false,
      ));
    }
    if (errors.isNotEmpty) throw DomainException(errors);
    // Any history for the id (even a later deletion) means it was confirmed.
    final existing = {
      for (final op in controller.operations)
        '${op.entity.name}|${op.entityId}',
    };
    final fresh = [
      for (final w in writes)
        if (!existing.contains('${w.entity.name}|${w.id}')) w,
    ];
    _set(ReceiptSessionState.confirming);
    if (fresh.isNotEmpty) await controller.editBatch(fresh);
    _result = ReceiptConfirmResult(
      written: fresh.length,
      skipped: writes.length - fresh.length,
    );
    _draft = null;
    _set(ReceiptSessionState.confirmed);
    return _result!;
  }
}

const Object _same = Object();
