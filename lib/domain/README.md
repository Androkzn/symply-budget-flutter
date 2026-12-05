# Offline financial domain core

Pure Dart; no Flutter, storage, network or crypto imports in the six core Dart
files. `budget_controller.dart` belongs to the parent integration and was not
modified by this domain slice.

Import `package:symply_budget_flutter/domain/budget.dart`. This preserves the
scaffold's `Money`, `LedgerEntry`, `calculateBudget`, `BudgetSnapshot` and
`AccountBalance` callers and exports the operation-log API. There is one Money
implementation and shared balance/actual projection functions.

## Integration API

- `Money(minor, currency: 'CAD')`: integer minor units, default CAD;
  `minorUnits` remains a compatibility alias for `minor`. The const constructor
  remains available for existing callers. Call `validate()` on raw constructed
  values at external boundaries. Parsing, decoding, arithmetic, operation
  validation and serialization all check currencies and ±9007199254740991 bounds.
  `Money.parse(text, currency)`, `toDecimalString()`, `toJson()` and
  `Money.fromJson(value)` avoid decimal floating point. Supported currencies:
  CAD, USD, EUR, GBP, MXN, CHF (two decimals), JPY (zero decimals).
- `BudgetOp`: immutable operation with `opId`, `hlc`, `deviceId`, `memberId`,
  `entity`, `entityId`, `action` and optional `fields`. Constructors validate
  patches; `fromJson()` validates decoded operations. `toJson()` contains only
  JSON-compatible values, including money `{minor, currency}`.
- `HlcClock(deviceId)`: `send(nowMs)` returns the next clock; `stamp` is its HLC.
  `receive(remoteStamp, nowMs)` returns `(clock, adopted)`. IDs and physical time
  are supplied by the caller. No hidden randomness or wall-clock reads.
- `createEntityOp(...)`, `updateEntityOp(...)`, `deleteEntityOp(...)` return
  `(op, clock)`. Creates validate complete entity bodies. Updates validate fields;
  cross-field rules are checked again when the merged record is materialized.
- `BudgetState.fold(ops, base: optionalState)`: immutable deterministic state.
  `state.apply(op)` returns a new state. `operations` is an immutable list.
- `state.toJson()` / `BudgetState.fromJson(map)`: versioned envelope
  `{schemaVersion: 1, ops: [...]}` retaining history, tombstones and stamps.
  Encrypt this entire envelope in the parent storage layer. Decoding rejects
  unsupported schema versions and malformed operations.
- `state.view` / `state.materialize(includeDeleted: true)`: validated
  `accounts`, `categoryGroups`, `categories`, `monthBudgets`, `transactions`,
  `settings`, plus `invalid` records with validation errors. Invalid merged
  records stay in history but do not affect projections.
- `BudgetEntity`: immutable `id`, `entity`, `fields`, audit metadata and convenience
  getters. Use getters appropriate to its entity kind: account `name`, `type`,
  `openingBalance`, `openingMinor`, `archived`; transaction `kind`, `amount`,
  `date`, `accountId`, `toAccountId`, `categoryId`; category `groupId`, `order`;
  month budget `categoryId`, `month`, `amount`. Optional payee/note remain in
  `fields`. Audit timestamps are HLC wall milliseconds, not strings.
- `accountBalance(view, accountId)`: opening + income − expense − outbound
  transfers + inbound transfers across all dates; rejects unknown/deleted account.
- `monthSummary(view, 'YYYY-MM')`: `categories`, `totals.budgeted`, `totals.spent`,
  `totals.income`, `totals.remaining` and informational `transfers`. Category lines
  expose budgeted/spent/remaining and strictly-greater `overBudget`.

```dart
final state = BudgetState.fold(operations);
final saved = jsonEncode(state.toJson()); // parent encrypts before writing
final restored = BudgetState.fromJson(
  Map<String, Object?>.from(jsonDecode(saved) as Map),
);
final summary = monthSummary(restored.view, '2026-11');
final balance = accountBalance(restored.view, accountId);
```

The example requires `dart:convert`. Do not persist only the materialized view:
that drops merge information. `fingerprint` is canonical JSON of the full retained
history, for equality/debug checks; it is not a cryptographic hash or a compacted
state format. Identical retries are retained once; even conflicting reuse of an
operation ID is ordered deterministically, following the reference's total order.
The scaffold adapter deduplicates identical entry IDs and rejects conflicting
reuse because it has no HLC for resolving edits.

## Semantics and decisions for integration

These mirror Ionic `a6a83fb` domain behavior unless called out below.

- One state represents one household. The parent must scope encrypted storage
  and incoming operations by household; no household identifier is invented inside
  the Ionic-compatible operation payload. Create settings before normal entry:
  settings constrain all Money fields to one household currency; projections
  otherwise default to CAD. No exchange rates or cross-currency transfers.
- Account types: chequing, savings, credit, cash. Negative opening balances are
  allowed; transactions must be positive and budgets non-negative.
- Expense and income require a category and forbid a destination. Transfers
  require a different destination and forbid a category. IDs are lowercase UUIDv4;
  settings ID is `settings`; month budget ID is `categoryId:YYYY-MM`, with only
  `amount` in stored fields. Dates are real Gregorian `YYYY-MM-DD` local dates.
- Per-field winners use `(hlc, opId, canonicalJson(value))`. Deletes are absorbing
  tombstones: an upsert never revives a deleted record, whatever its HLC (RN
  e112797 `packages/local-first/src/projection/projection.ts:28-32`,
  `:1070-1084`; this overrides SPRING_TRD TR-OP-1). A row that must exist again
  gets a new id (`freshSeededUuid`), or, for ids parsed as keys (month cap,
  sub-budget), is cleared by nulling its value fields instead of deleted.
  Creation/change authors derive from first upsert/latest operation.
- HLC counter carries after 9999; remote times over five minutes ahead are still
  merged but not adopted by the local clock. The caller persists clock/session
  progress or reconstructs it from retained operations.
- Reference validation checks ID format, not referenced-record existence. This
  permits out-of-order sync. The parent should validate account/category existence
  for local commands, as its controller currently does. No cascade deletion is
  invented. A transaction may still refer to a deleted account/category.
- Month totals cover household activity rather than one account. Account balances
  inspect only source/destination matches. Deleted transactions never contribute.
  Transfers affect neither monthly spent nor income and are separately reported.
- Category order is group order, category order, name, ID. Archived categories
  appear only when they have a budget or expense activity in that month.
  **Inherited ambiguity:** deleted/missing categories are omitted from monthly
  budget/spending rollups, even if their transactions still exist. Income and
  transfers are counted independently of category visibility. Confirm category
  deletion policy before exposing destructive category deletion in UI.
- Division is display-only, exact half-even. No rounded amount is stored.
- The full operation history is serialized for simplicity; no compaction,
  migrations, persistence, encryption, transport or UI is included here.

## Source provenance and requirement conflicts

Verification date: 2026-12-03. Ionic sources were read with `git show` from
`a6a83fbfaf7188a040975286abfa8fa5243f0e90`: `docs/BRD.md`, `docs/TRD.md`,
`app/src/app/domain/{README,entities,money,ids,hlc,ops,state,validation,projections}`
and projection test sources. The shared RN product baseline takes precedence for
product semantics; Ionic supplies the concrete account/operation contract.

The RN checkout is `/Users/andreitekhtelev/Desktop/Symply Budget`, HEAD
`e11279787b4a7374e44593defee3878df426bc6d`. The following files are **local audit
snapshots**, not files pinned by that commit. Their audit date is 2026-12-02;
the hashes below were measured 2026-12-03. The parent captures authoritative
copies into `specification/`.

| RN local source | SHA-256 |
|---|---|
| `documents/requirements/REACT_NATIVE_BUSINESS_REQUIREMENTS.md` | `0962624e7adb494e8716f439562fb6d0c2300568354ff4c0f2b3dc9db21e73ac` |
| `documents/requirements/REACT_NATIVE_TECHNICAL_REQUIREMENTS.md` | `bc73e6d749eb6827f67468b178334f51b40b2f86814401698a8bab7d02213102` |
| `documents/requirements/REACT_NATIVE_ACCEPTANCE_MATRIX.md` | `c9bd6726070e38a5c165a71ff1f2ac04cf33835ca25c23861fc461bfa2ec3ac6` |
| `docs/parity/PRODUCT_BASELINE.md` | `3eb6f46b5a51f82ac786f5613c98f24b9496b9d24b36f078a0aaccca369c154c` |

Meaningful conflicts/limits:

1. RN's audited Local Transfer is a next-month history entry without an account
   pair. The shared SB-BUD-3 / AC-BUD-02 explicitly require a pair of opposite
   balance movements. This implementation satisfies the shared baseline using
   Ionic's concrete accounts; it does not copy the audited RN gap.
2. Requirement numbering differs: shared SB-BUD-1..4 combine a much wider feature
   set than Ionic SB-BUD-1..7. This slice covers accounts, categories, monthly
   budgets and expense/income/transfer CRUD; `spending.dart` (W10, AC-BUD-04)
   adds expense tags, discounts, tax, insurance claims/reimbursements, returns,
   bulk edit/delete and filters. Planned items are not claimed.
3. The shared baseline refers to a specified rounding policy without restating it;
   Ionic TR-MONEY-3 explicitly specifies half-even and supplies the implemented
   rule. RN's pinned minor-unit helper itself only asserts integer values and
   does not enforce the shared exactness bounds. Safe bounds are enforced here.
4. The serialization envelope is a local integration choice, not the RN SQLite
   schema or encrypted wire protocol. Entity audit timestamps use milliseconds in
   this Dart API; Ionic materializes ISO strings from the same HLC wall times.
   Validation preserves domain rules and typed error lists; generic invalid-value
   codes for some text/date checks are not a byte-for-byte Ionic error-code port.

## Verification and acceptance handoff

`test/domain/core_test.dart` contains 27 targeted tests; the three existing
`test/budget_test.dart` cases remain unchanged. All **30 passed on Dart VM and
Chrome** on 2026-12-03. Analysis with `--fatal-infos` reported **no issues** for
all six core files and the targeted test. Parent-owned controller was excluded
from this domain verification scope.

| Requirement/case | Domain evidence | Remaining gate |
|---|---|---|
| Shared AC-BUD-01, Ionic SB-BUD-3/5, TR-OP-3 | Expense/income edits/deletes update the same log-derived balances and summaries; audit author metadata | Offline UI journey |
| Shared AC-BUD-02, Ionic SB-AC-9 | 100.00 transfer changes both balances oppositely while spent/income/remaining stay unchanged | UI journey |
| Shared AC-BUD-03, Ionic SB-AC-10 / TR-MONEY | Seeded 1000-operation arithmetic and mixed transaction conservation, parsing/overflow/currency boundaries, signed half-even ties | Domain property slice passed |
| Shared SB-BUD-4 / Ionic SB-BUD-7 | Valid dates, month-end exclusion and per-account scoping | Wider dates/returns/tax/claims scope deferred |
| Shared AC-BUD-04 / SB-BUD-2/4 | `test/domain/spending_test.dart`: tag normalisation and stored-form rules, claim status/percent/follow-up/net cost, tax rate grid and half-up rounding, returns (remove/reduce/scale/refusals), return candidates, filters/sorts, atomic bulk edit/delete, month/year boundaries, vault round trip | Native journey `integration_test/android_bud_boundaries_test.dart` |
| TR-OP-1 / shared SB-SYNC-1 domain portion | 40 shuffled folds with duplicates, per-field concurrency across devices, absorbing deletes vs later-stamped edits in both orders, canonical tie-breaks | Actual two-client encrypted sync |
| Storage integration prerequisite | JSON roundtrip retains tombstones, metadata and future merge behavior; unknown version rejects | Encrypted write/restart/native offline journey |

Commands, run from the Flutter repository:

```sh
dart analyze --fatal-infos lib/domain/budget.dart lib/domain/money.dart lib/domain/operations.dart lib/domain/projections.dart lib/domain/state.dart lib/domain/validation.dart test/domain/core_test.dart
flutter test --no-pub --reporter expanded test/domain test/budget_test.dart
flutter test --no-pub --platform chrome --reporter expanded test/domain test/budget_test.dart
dart format --output=none --set-exit-if-changed lib/domain/budget.dart lib/domain/money.dart lib/domain/operations.dart lib/domain/projections.dart lib/domain/state.dart lib/domain/validation.dart test/domain/core_test.dart
```

Sanitized incident notes for the parent delivery journal:

- `spec_gap`, resolved provenance: the first git reads of RN audit paths failed
  because those files exist only locally. Read the dated snapshots and recorded
  hashes; did not attribute their contents to commit e112797.
- `implementation_defect`, resolved: initial new test failed to compile because a
  fixture ID shadowed the test `group` function. Renamed the fixture; all 30 tests
  subsequently passed on VM and Chrome.
- `verification_gap`, resolved: an early analysis command ran in the RN directory
  and did not analyze Flutter. The explicit Flutter-scoped command above passed.
- Scope clarification: initial ownership protected scaffold `budget.dart`; the
  user subsequently authorized modifying it and required a single Money/totals
  implementation. Converted it to a compatibility adapter; parent controller
  stayed untouched. Initial style diagnostics were fixed before final evidence.

No pubspec changes, commits or pushes were made by this slice. Next integration:
use the parent's persistence-before-publish controller with this state envelope,
then verify encrypted restart/offline and the full AC-BUD-01/02 journeys.

Verified implementation fingerprint (SHA-256 over each ordered relative path, NUL,
file bytes, NUL; order is the six core files then targeted test as in commands
above): `ee78158c992513f10080098181f16370b720952cbd8f1da60e9a7d609486e102`. Documentation and parent-owned files are excluded.

## Spending detail (AC-BUD-04)

Transaction fields added (all optional, expense-only, checked at write time by
`validateSpendingWrite`): `tags` (canonical list, ≤10 × ≤32 code points),
`saved` and `tax` (Money ≥ 0, tax ≤ amount), `claimType`
(health|pet|car|property), `reimbursed` (≤ amount), `reimbursedDate`,
`claimFollowUpDate`, `claimSettled`. A claim's `amount` is the gross paid;
projections count `netAmount` = amount − reimbursed (capped). Relational rules
are enforced on local writes only, so a concurrent merge never wedges sync;
readers cap instead. `BudgetController.editBatch` commits several ops in one
durable write (bulk actions).
