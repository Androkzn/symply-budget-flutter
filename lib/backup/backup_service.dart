/// Encrypted local backup and restore of every ledger the device vault holds
/// (SB-BACKUP-1/2, AC-BACKUP-01).
///
/// Ports RN `src/features/budget/local/backup/budgetBackup.ts` (e112797):
///
/// * **One bundle, one phrase.** Every ledger on the device (the active one and
///   every parked household/personal ledger) is sealed as its own v3 section
///   under the device's one recovery phrase (RN `backupPhrase.ts`), so a
///   damaged section never takes the others with it.
/// * **Ledger only, never keys.** Like RN `SNAPSHOT_OMITTED_KEYS`
///   (`crypto`), relay keyrings, inbox/outbox journals, sync checkpoints and
///   household membership records are not in the file: membership and keys
///   come back by signing in / joining, never from a file.
/// * **Dry run first.** [BackupService.preview] verifies and plans without
///   writing (RN BR-051 `verifyBudgetBackupFile`). [BackupService.apply] writes
///   every selected ledger in ONE encrypted vault replacement: either all
///   planned ledgers change or none does.
/// * **Merge, live wins** for a ledger already in use (RN D-20
///   `applyRestorePayload`); **adopt** (replace) only a ledger that holds
///   nothing but its setup settings, the RN `findEmptyLocalHousehold` rule.
///   A household whose keys are not on this device is skipped and reported
///   ("Join that household here first, then restore", RN wording).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:cryptography/dart.dart' show DartSha256;
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../domain/budget.dart';
import '../households/household_service.dart' show HouseholdService;
import '../vault/encrypted_vault.dart';
import 'backup.dart';
import 'backup_destinations.dart';

/// Ledger id used inside backups for the budget not bound to any household.
const personalLedgerId = 'personal';

/// Vault namespace of the device's one recovery phrase (RN keeps it in the
/// keychain; here it lives inside the OS-keyed encrypted vault). Never backed up.
const backupPhraseNamespace = 'backupPhrase';

enum BackupFailureKind {
  /// The vault is locked or not open. Nothing was read or written.
  locked,

  /// The phrase is not twelve (or another valid BIP39 length) checksum-valid
  /// English words.
  invalidPhrase,

  /// A valid phrase that opens no section of this file (or every section is
  /// damaged: AES-GCM cannot tell the two apart).
  wrongPhrase,

  /// Readable JSON, but not a Symply backup file.
  notABackup,

  /// The file header (salt, KDF, sections) is damaged.
  corruptHeader,

  /// A Symply backup in a format version this app does not read.
  unsupportedVersion,

  /// The file ends early (incomplete JSON).
  truncated,

  /// The file opened but its contents cannot be restored.
  damaged,

  /// Nothing in the file can be restored onto this device.
  nothingToRestore,

  /// Restoring would produce an invalid ledger; nothing was written.
  conflict,

  /// The local data changed after the preview; preview again.
  changed,

  /// Local encrypted storage failed. The previous data is preserved.
  storage,

  /// The device has no ledger to back up.
  nothingToBackUp,
}

class BackupFailure implements Exception {
  const BackupFailure(this.kind);
  final BackupFailureKind kind;
  @override
  String toString() => 'BackupFailure: ${kind.name}';
}

/// RN `BudgetRestoreProgressStage`.
enum RestoreStage { preparing, derivingKey, decrypting, applying, done }

class RestoreProgress {
  const RestoreProgress(this.stage, this.progress, this.message);
  final RestoreStage stage;

  /// Rough 0..1 floor for the UI.
  final double progress;
  final String message;
}

typedef RestoreProgressCallback = void Function(RestoreProgress update);

/// Runs CPU-heavy Argon2 work off the UI isolate by default.
typedef BackupWorker = Future<R> Function<R>(FutureOr<R> Function() task);
Future<R> isolateBackupWorker<R>(FutureOr<R> Function() task) =>
    Isolate.run(task);
Future<R> inlineBackupWorker<R>(FutureOr<R> Function() task) async => task();

/// Per-ledger counts (RN `BudgetRestoreSummary` / coverage).
class LedgerCounts {
  const LedgerCounts({
    required this.accounts,
    required this.categories,
    required this.transactions,
    required this.monthlyBudgets,
    required this.wishes,
    required this.wishEntries,
    required this.operations,
  });
  factory LedgerCounts.of(BudgetState state) {
    final view = state.view;
    return LedgerCounts(
      accounts: view.accounts.length,
      categories: view.categories.length,
      transactions: view.transactions.length,
      monthlyBudgets: view.monthBudgets.length,
      wishes: view.of(EntityKind.wish).length,
      wishEntries: view.of(EntityKind.wishEntry).length,
      operations: state.operations.length,
    );
  }
  final int accounts,
      categories,
      transactions,
      monthlyBudgets,
      wishes,
      wishEntries,
      operations;

  /// RN `getBudgetRestoreBreakdownLines`.
  List<String> get lines {
    String line(int n, String one, String many) => '$n ${n == 1 ? one : many}';
    return [
      line(accounts, 'account', 'accounts'),
      line(categories, 'category', 'categories'),
      line(transactions, 'transaction', 'transactions'),
      line(monthlyBudgets, 'monthly budget', 'monthly budgets'),
      line(wishes, 'wish', 'wishes'),
      line(wishEntries, 'wish note or link', 'wish notes and links'),
    ];
  }
}

class LedgerCoverage {
  const LedgerCoverage(this.ledgerId, this.name, this.counts);
  final String ledgerId, name;
  final LedgerCounts counts;
}

class BackupArchive {
  const BackupArchive({
    required this.json,
    required this.phrase,
    required this.phraseIsNew,
    required this.fileName,
    required this.coverage,
    required this.ledgerDigests,
    required this.createdAt,
  });

  /// The sealed v3 bundle.
  final String json;
  final String phrase;

  /// True when this backup minted the device phrase: show it (RN sheet).
  final bool phraseIsNew;
  final String fileName;
  final List<LedgerCoverage> coverage;

  /// SHA-256 of each sealed ledger's canonical form, by ledger id.
  final Map<String, String> ledgerDigests;
  final DateTime createdAt;
}

/// What [BackupService.apply] will do with one section of the file.
enum RestoreAction {
  /// Merge into a ledger in use; existing entries win (RN D-20).
  merge,

  /// Replace a ledger that only holds its setup settings (RN adopt).
  adopt,

  /// Create the missing personal ledger beside the active household.
  create,

  /// The household's keys are not on this device; join it first.
  notOnDevice,

  /// The section could not be opened or read.
  damaged,

  /// Restoring it would produce an invalid ledger.
  conflict,
}

class RestoreSection {
  const RestoreSection({
    required this.ledgerId,
    required this.name,
    required this.action,
    this.counts,
    this.added = 0,
    this.isActive = false,
  });
  final String ledgerId;

  /// Name from inside the ciphertext, or the local ledger's, or a fallback.
  final String name;
  final RestoreAction action;
  final LedgerCounts? counts;

  /// Operations the merge adds to the live ledger.
  final int added;

  /// The section targets the ledger that is open right now.
  final bool isActive;
  bool get applicable =>
      action == RestoreAction.merge ||
      action == RestoreAction.adopt ||
      action == RestoreAction.create;
}

/// Verified, not yet applied. Holds decrypted ledgers in memory: discard it.
class RestorePreview {
  RestorePreview._(
    this.version,
    this.sections,
    this._states,
    this._bases,
    this._payloads,
  );

  /// A plan with no decrypted ledgers, for page tests only.
  @visibleForTesting
  factory RestorePreview.forTesting(
    int version,
    List<RestoreSection> sections,
  ) => RestorePreview._(version, List.unmodifiable(sections), {}, {}, {});

  final int version;
  final List<RestoreSection> sections;
  final Map<String, BudgetState> _states;
  final Map<String, String?> _bases;
  final Map<String, BackupPayload> _payloads;
  bool get canApply => sections.any((s) => s.applicable);

  /// Some sections will not be restored; the UI must say so before applying.
  bool get partial => sections.any((s) => !s.applicable);
}

class RestoreOutcome {
  const RestoreOutcome(this.sections, this.ledgerDigests);
  final List<RestoreSection> sections;

  /// Durable SHA-256 of every ledger after the write, by ledger id.
  final Map<String, String> ledgerDigests;
  List<RestoreSection> get restored =>
      sections.where((s) => s.applicable).toList();
}

/// Snapshot-of-vault helper: every ledger by id, active first.
class _Ledgers {
  _Ledgers(this.activeId, this.byId, this.bindings);
  final String activeId;
  final Map<String, Map<String, Object?>> byId;
  final Map<String, dynamic>? bindings;
}

String _sha(String value) => const DartSha256()
    .hashSync(utf8.encode(value))
    .bytes
    .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
    .join();

/// SHA-256 over the canonical operation log (`BudgetState.fingerprint`).
String ledgerDigest(BudgetState state) => _sha(state.fingerprint);

_Ledgers _ledgersOf(Map<String, dynamic> root) {
  if (root['version'] != 1 ||
      root['deviceId'] is! String ||
      root['ledger'] is! Map) {
    throw const BackupFailure(BackupFailureKind.storage);
  }
  final raw = root[HouseholdService.namespace];
  Map<String, dynamic>? bindings;
  String? active;
  var parked = const <String, dynamic>{};
  if (raw != null) {
    if (raw is! Map<String, dynamic> ||
        raw['parked'] is! Map<String, dynamic> ||
        (raw['active'] != null && raw['active'] is! String)) {
      throw const BackupFailure(BackupFailureKind.storage);
    }
    bindings = raw;
    active = raw['active'] as String?;
    parked = raw['parked'] as Map<String, dynamic>;
  }
  final activeId = active ?? personalLedgerId;
  final byId = <String, Map<String, Object?>>{
    activeId: Map<String, Object?>.from(root['ledger'] as Map),
  };
  final others = parked.keys.toList()..sort();
  for (final id in others) {
    final ledger = parked[id];
    if (ledger is! Map || id == activeId) {
      throw const BackupFailure(BackupFailureKind.storage);
    }
    byId[id] = Map<String, Object?>.from(ledger);
  }
  return _Ledgers(activeId, byId, bindings);
}

BudgetState _state(Map<String, Object?> json) {
  try {
    return BudgetState.fromJson(json);
  } catch (_) {
    throw const BackupFailure(BackupFailureKind.storage);
  }
}

String _ledgerName(BudgetState state, String id) {
  final name = state.view.settings?.fields['name'];
  if (name is String && name.trim().isNotEmpty) return name.trim();
  return id == personalLedgerId ? 'Personal budget' : 'Household';
}

/// Holds nothing but setup settings: safe to adopt (RN findEmptyLocalHousehold).
bool _untouched(BudgetState state) =>
    state.operations.every((op) => op.entity == EntityKind.settings);

/// Cheap header checks before any Argon2 work: truncated, not JSON, not ours,
/// unsupported version. The codec repeats them authoritatively.
void inspectBackupHeader(String fileJson) {
  final Object? decoded;
  try {
    decoded = jsonDecode(fileJson);
  } on FormatException {
    final text = fileJson.trimLeft();
    throw BackupFailure(
      text.startsWith('{') && !fileJson.trimRight().endsWith('}')
          ? BackupFailureKind.truncated
          : BackupFailureKind.notABackup,
    );
  }
  if (decoded is! Map || decoded['format'] != backupFormat) {
    throw const BackupFailure(BackupFailureKind.notABackup);
  }
  final version = decoded['version'];
  if (version is! int) {
    throw const BackupFailure(BackupFailureKind.corruptHeader);
  }
  if (version != 2 && version != 3) {
    throw const BackupFailure(BackupFailureKind.unsupportedVersion);
  }
}

Future<String> _sealOff(
  BackupWorker worker,
  List<BackupPayload> payloads,
  String phrase,
  String createdAt,
  String deviceId,
) => worker(
  () async => (await BackupCodec().createBundle(
    payloads,
    phrase: phrase,
    createdAt: createdAt,
    deviceId: deviceId,
  )).json,
);

Future<BackupVerification> _verifyOff(
  BackupWorker worker,
  String fileJson,
  String phrase,
) => worker(() => BackupCodec().verify(fileJson, phrase));

/// What the page needs from the service; [BackupService] implements it.
abstract interface class BackupOperations {
  Future<({String phrase, bool created})> recoveryPhrase();
  Future<String> rotatePhrase();
  Future<BackupArchive> createBackup();
  Future<RestorePreview> preview(
    String fileJson,
    String phrase, {
    RestoreProgressCallback? onProgress,
  });
  Future<RestoreOutcome> apply(
    RestorePreview preview, {
    RestoreProgressCallback? onProgress,
  });
}

/// UI-free backup/restore over the open device vault.
///
/// Callers holding a `BudgetController` for the active ledger MUST lock it
/// (and stop sync) before [apply] and rebuild it from the vault afterwards,
/// exactly as after a household switch: a stale controller would persist the
/// pre-restore ledger over the restored one.
class BackupService implements BackupOperations {
  BackupService({
    required this.vault,
    this.worker = isolateBackupWorker,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final EncryptedVault vault;
  final BackupWorker worker;
  final DateTime Function() _clock;

  Future<Map<String, dynamic>> _read() async {
    try {
      return await vault.readDevice();
    } on VaultLocked {
      throw const BackupFailure(BackupFailureKind.locked);
    } on BackupFailure {
      rethrow;
    } catch (_) {
      throw const BackupFailure(BackupFailureKind.storage);
    }
  }

  Future<void> _update(
    Map<String, dynamic> Function(Map<String, dynamic>) transform,
  ) async {
    try {
      await vault.updateDevice(transform);
    } on VaultLocked {
      throw const BackupFailure(BackupFailureKind.locked);
    } catch (_) {
      throw const BackupFailure(BackupFailureKind.storage);
    }
  }

  static String? _storedPhrase(Map<String, dynamic> root) {
    final value = root[backupPhraseNamespace];
    if (value is Map && value['v'] == 1 && value['phrase'] is String) {
      return value['phrase'] as String;
    }
    return null;
  }

  /// The device's one recovery phrase, minted and stored on first use
  /// (RN `backupPhrase.ts`). [created] is true when this call minted it.
  @override
  Future<({String phrase, bool created})> recoveryPhrase() async {
    final existing = _storedPhrase(await _read());
    if (existing != null && await RecoveryPhrase.isValid(existing)) {
      return (phrase: existing, created: false);
    }
    final minted = await RecoveryPhrase.generate();
    var phrase = minted;
    await _update((root) {
      final raced = _storedPhrase(root);
      if (raced != null && raced != existing) {
        phrase = raced;
        return root;
      }
      return {
        ...root,
        backupPhraseNamespace: {'v': 1, 'phrase': minted},
      };
    });
    return (phrase: phrase, created: phrase == minted);
  }

  /// RN `rotateBudgetBackupPhrase`: backups from now on use new words; old
  /// files still need the old phrase.
  @override
  Future<String> rotatePhrase() async {
    final minted = await RecoveryPhrase.generate();
    await _update(
      (root) => {
        ...root,
        backupPhraseNamespace: {'v': 1, 'phrase': minted},
      },
    );
    return minted;
  }

  /// Canonical digest of every ledger in the vault, by ledger id.
  Future<Map<String, String>> ledgerDigests() async {
    final ledgers = _ledgersOf(await _read());
    return {
      for (final entry in ledgers.byId.entries)
        entry.key: ledgerDigest(_state(entry.value)),
    };
  }

  /// Seal every ledger on the device into one v3 bundle (RN
  /// `buildBudgetBackupBundle`). Writes nothing except a first-use phrase.
  @override
  Future<BackupArchive> createBackup({
    BackupRetention retention = BackupRetention.replace,
  }) async {
    final root = await _read();
    final ledgers = _ledgersOf(root);
    if (ledgers.byId.isEmpty) {
      throw const BackupFailure(BackupFailureKind.nothingToBackUp);
    }
    final now = _clock().toUtc();
    final createdAt = now.toIso8601String();
    final deviceId = root['deviceId'] as String;
    final payloads = <BackupPayload>[];
    final coverage = <LedgerCoverage>[];
    final digests = <String, String>{};
    for (final entry in ledgers.byId.entries) {
      final state = _state(entry.value);
      final name = _ledgerName(state, entry.key);
      payloads.add(
        BackupPayload.forState(
          state: state,
          householdId: entry.key,
          deviceId: deviceId,
          keyEpoch: _epoch(root, entry.key),
          createdAt: createdAt,
          householdName: name,
        ),
      );
      coverage.add(LedgerCoverage(entry.key, name, LedgerCounts.of(state)));
      digests[entry.key] = ledgerDigest(state);
    }
    final phrase = await recoveryPhrase();
    final String json;
    try {
      json = await _sealOff(
        worker,
        payloads,
        phrase.phrase,
        createdAt,
        deviceId,
      );
    } catch (_) {
      throw const BackupFailure(BackupFailureKind.storage);
    }
    return BackupArchive(
      json: json,
      phrase: phrase.phrase,
      phraseIsNew: phrase.created,
      fileName: bundleBackupFileName(retention, now),
      coverage: List.unmodifiable(coverage),
      ledgerDigests: Map.unmodifiable(digests),
      createdAt: now,
    );
  }

  static int _epoch(Map<String, dynamic> root, String ledgerId) {
    final journals = root['relayOutbox'];
    if (journals is Map && journals[ledgerId] is Map) {
      final epoch = (journals[ledgerId] as Map)['epoch'];
      if (epoch is int && epoch >= 1) return epoch;
    }
    return 1;
  }

  /// Verify [fileJson] with [phrase] and plan the restore. Writes nothing.
  @override
  Future<RestorePreview> preview(
    String fileJson,
    String phrase, {
    RestoreProgressCallback? onProgress,
  }) async {
    void report(RestoreStage stage, double value, String message) {
      try {
        onProgress?.call(RestoreProgress(stage, value, message));
      } catch (_) {
        // UI progress must never fail the restore (RN).
      }
    }

    report(RestoreStage.preparing, 0.02, 'Preparing…');
    inspectBackupHeader(fileJson);
    final normalized = RecoveryPhrase.normalize(phrase);
    if (!await RecoveryPhrase.isValid(normalized)) {
      throw const BackupFailure(BackupFailureKind.invalidPhrase);
    }
    report(RestoreStage.derivingKey, 0.08, 'Decrypting…');
    final BackupVerification verified;
    try {
      verified = await _verifyOff(worker, fileJson, normalized);
    } catch (_) {
      throw const BackupFailure(BackupFailureKind.damaged);
    }
    switch (verified.status) {
      case BackupStatus.invalidPhrase:
        throw const BackupFailure(BackupFailureKind.invalidPhrase);
      case BackupStatus.decryptFailed:
        throw const BackupFailure(BackupFailureKind.wrongPhrase);
      case BackupStatus.corrupt:
        throw BackupFailure(switch (verified.errorCode) {
          'unsupported_version' => BackupFailureKind.unsupportedVersion,
          'unsupported_format' => BackupFailureKind.notABackup,
          'corrupt_payload' => BackupFailureKind.damaged,
          _ => BackupFailureKind.corruptHeader,
        });
      case BackupStatus.ok || BackupStatus.partial:
        break;
    }
    report(RestoreStage.decrypting, 0.9, 'Opening backup…');
    final opened = verified.version == 2
        ? [
            BackupSectionResult(
              verified.payload!.householdId,
              BackupStatus.ok,
              payload: verified.payload,
            ),
          ]
        : verified.sections;
    final ledgers = _ledgersOf(await _read());
    final sections = <RestoreSection>[];
    final states = <String, BudgetState>{};
    final bases = <String, String?>{};
    final payloads = <String, BackupPayload>{};
    for (final section in opened) {
      final id = section.householdId;
      final payload = section.payload;
      final live = ledgers.byId[id];
      final localState = live == null ? null : _state(live);
      final fallbackName = localState != null
          ? _ledgerName(localState, id)
          : (id == personalLedgerId ? 'Personal budget' : 'Household');
      final name = payload?.householdName?.trim().isNotEmpty == true
          ? payload!.householdName!.trim()
          : fallbackName;
      RestoreSection plan(RestoreAction action, [BudgetState? restored]) =>
          RestoreSection(
            ledgerId: id,
            name: name,
            action: action,
            counts: restored == null ? null : LedgerCounts.of(restored),
            isActive: id == ledgers.activeId,
            added: restored == null
                ? 0
                : restored.operations.length -
                      (action == RestoreAction.merge
                          ? localState!.operations.length
                          : 0),
          );
      if (section.status != BackupStatus.ok || payload == null) {
        sections.add(plan(RestoreAction.damaged));
        continue;
      }
      final BudgetState backup;
      try {
        backup = BudgetState.fromJson(
          Map<String, Object?>.from(jsonDecode(payload.snapshotJson) as Map),
        );
      } catch (_) {
        // e.g. an RN row snapshot: never silently drop unknown tables.
        sections.add(plan(RestoreAction.damaged));
        continue;
      }
      if (backup.view.invalid.isNotEmpty) {
        sections.add(plan(RestoreAction.damaged));
        continue;
      }
      if (localState == null) {
        if (id == personalLedgerId && ledgers.bindings != null) {
          sections.add(plan(RestoreAction.create, backup));
          states[id] = backup;
          bases[id] = null;
        } else {
          sections.add(plan(RestoreAction.notOnDevice));
        }
        continue;
      }
      if (_untouched(localState)) {
        sections.add(plan(RestoreAction.adopt, backup));
        states[id] = backup;
        bases[id] = ledgerDigest(localState);
        continue;
      }
      final BudgetState merged;
      try {
        merged = mergeRecoveredState(
          live: localState,
          payload: payload,
          expectedHouseholdId: id,
        );
      } catch (_) {
        sections.add(plan(RestoreAction.damaged));
        continue;
      }
      if (merged.view.invalid.isNotEmpty) {
        sections.add(plan(RestoreAction.conflict));
        continue;
      }
      sections.add(plan(RestoreAction.merge, merged));
      payloads[id] = payload;
      bases[id] = ledgerDigest(localState);
    }
    if (!sections.any((s) => s.applicable)) {
      if (sections.every((s) => s.action == RestoreAction.damaged)) {
        throw const BackupFailure(BackupFailureKind.damaged);
      }
      if (sections.every((s) => s.action == RestoreAction.conflict)) {
        throw const BackupFailure(BackupFailureKind.conflict);
      }
    }
    return RestorePreview._(
      verified.version ?? 0,
      List.unmodifiable(sections),
      states,
      bases,
      payloads,
    );
  }

  /// Apply every applicable section of [preview] in one atomic vault write.
  /// Refuses with [BackupFailureKind.changed] if any target ledger differs
  /// from the one previewed; on any failure no ledger changes.
  @override
  Future<RestoreOutcome> apply(
    RestorePreview preview, {
    RestoreProgressCallback? onProgress,
  }) async {
    if (!preview.canApply) {
      throw const BackupFailure(BackupFailureKind.nothingToRestore);
    }
    try {
      onProgress?.call(
        const RestoreProgress(RestoreStage.applying, 0.95, 'Writing ledger…'),
      );
    } catch (_) {}
    BackupFailure? refused;
    final expected = <String, String>{};
    await _update((root) {
      try {
        return _applyTo(root, preview, expected);
      } on BackupFailure catch (failure) {
        refused = failure;
      } catch (_) {
        refused = const BackupFailure(BackupFailureKind.conflict);
      }
      expected.clear();
      return root; // Unchanged content: nothing restored.
    });
    if (refused != null) throw refused!;
    final digests = await ledgerDigests();
    for (final entry in expected.entries) {
      if (digests[entry.key] != entry.value) {
        throw const BackupFailure(BackupFailureKind.storage);
      }
    }
    try {
      onProgress?.call(const RestoreProgress(RestoreStage.done, 1, 'Restored'));
    } catch (_) {}
    return RestoreOutcome(preview.sections, Map.unmodifiable(digests));
  }

  Map<String, dynamic> _applyTo(
    Map<String, dynamic> current,
    RestorePreview preview,
    Map<String, String> expected,
  ) {
    final next = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(current)) as Map,
    );
    final ledgers = _ledgersOf(next);
    final writes = <String, Map<String, Object?>>{};
    for (final section in preview.sections.where((s) => s.applicable)) {
      final id = section.ledgerId;
      final live = ledgers.byId[id];
      final base = preview._bases[id];
      final liveDigest = live == null ? null : ledgerDigest(_state(live));
      if (liveDigest != base) {
        throw const BackupFailure(BackupFailureKind.changed);
      }
      final BudgetState result;
      if (section.action == RestoreAction.merge) {
        result = mergeRecoveredState(
          live: _state(live!),
          payload: preview._payloads[id]!,
          expectedHouseholdId: id,
        );
      } else {
        result = preview._states[id]!;
      }
      if (result.view.invalid.isNotEmpty) {
        throw const BackupFailure(BackupFailureKind.conflict);
      }
      writes[id] = result.toJson();
      expected[id] = ledgerDigest(result);
    }
    for (final entry in writes.entries) {
      if (entry.key == ledgers.activeId) {
        next['ledger'] = entry.value;
      } else {
        final bindings = next[HouseholdService.namespace];
        if (bindings is! Map) {
          throw const BackupFailure(BackupFailureKind.changed);
        }
        (bindings['parked'] as Map)[entry.key] = entry.value;
      }
    }
    return next;
  }
}
