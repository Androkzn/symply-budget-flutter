# Versioned encrypted backup codec handoff

Verified 2026-12-03. Scope: new `lib/backup/` and `test/backup/` files only.
No dependency, vault, domain, controller, main, UI, or persistence files changed.
No commit or push. The preceding controller handoff remains complete: eight
controller tests passed with no production-controller changes or reported defects.

## Dependencies and source authority

No new package is needed. The already-installed `cryptography 2.9.0` supplies
Argon2id (version 19 / 0x13), AES-256-GCM and SHA-256, verified from its local
source and against the independent RN implementation. No PBKDF2 backup KDF and
no mock/placeholder recovery vocabulary is used.

The complete English BIP39 vocabulary was vendored from the RN checkout's
`@scure/bip39 1.6.0`, with its MIT license in `BIP39_LICENSE.txt`.
Source word-list module SHA-256:
`3e06402e5ee2eccd6b2ded3a888717dc8845a0750eeb73e27a4f7676c356f4ea`.
License SHA-256:
`1565efd0ec4580bfaa96c7eeaaa9af3791baa1cc562c3bde62d0a055910b9ec7`.
BIP39 encoding and checksum verification use the installed SHA-256 primitive.

Canonical RN repository: `/Users/andreitekhtelev/Desktop/Symply Budget`,
commit **e11279787b4a7374e44593defee3878df426bc6d**. Unlike the local requirement
audits, the implementation sources below are actually present at that commit:

| Source | SHA-256 of pinned contents |
|---|---|
| `packages/local-first/src/backup/archive.ts` | `1d8f9de8fff9e37ff79c0ddb75d890af4a24f3690e0d9563764a665a0eda6f08` |
| `packages/local-first/src/backup/bundle.ts` | `549a5725ad6ecb68852194d3ce4897fb310882571784c6d1a3a0670102b417aa` |
| `packages/local-first/src/backup/phrase.ts` | `d8781bc96318cc26fbf33a7a57ada00f618de2c8cbf0ba2116e17e900680895d` |

Also read at that revision: `crypto/{keys,aead,base64,bytes}.ts`, backup unit tests,
`src/features/budget/local/{backup/budgetBackup,engine,projection}.ts`, and
`packages/local-first/src/projection/projection.ts`. The latter specifies the
synthetic restore stamp and D-20 live-wins behavior. Shared acceptance authority
is the parent's captured `specification/PRODUCT_BASELINE.md`, SB-BACKUP-1/2,
AC-BACKUP-01. Native/integration acceptance is not claimed by this codec test.

## Exact encrypted-container contract

All JSON and text inputs are UTF-8. JSON whitespace is insignificant; Dart emits
compact JSON (RN pretty-prints v2). The encrypted `snapshotJson` and optional
`attachmentsJson` strings are preserved exactly and are caller-defined.

| Detail | Contract |
|---|---|
| Format string | `symply-local-first-backup` |
| Supported versions | 2: one household; 3: independently sealed household sections |
| Phrase generation | 16 CSPRNG bytes, English BIP39, 128 entropy bits + 4 SHA-256 checksum bits = 12 words |
| Phrase normalization | Trim, lowercase, collapse whitespace |
| Phrase validation | English word-list membership AND BIP39 checksum; generated phrases are always 12 words. Reading also accepts valid 15/18/21/24-word BIP39 phrases, matching RN's underlying validator |
| KDF password | UTF-8 of lowercase hexadecimal BIP39 entropy, e.g. 32 ASCII hex characters for 12 words; **not mnemonic text, raw entropy bytes, or a BIP39 seed** |
| KDF | Argon2id, version 0x13, 32-byte output |
| New-file profile | `{t:2,m:19456,p:1,dkLen:32}`, memory in 1024-byte blocks |
| Legacy profile | `{t:3,m:65536,p:1,dkLen:32}`; absent KDF metadata selects this profile |
| Salt | Fresh 16 CSPRNG bytes, standard padded Base64 in `saltB64` |
| AEAD | AES-256-GCM, fresh 12-byte nonce for every ciphertext, 16-byte authentication tag |
| Envelope | Standard padded Base64 of `nonce || ciphertext || tag` in `ciphertextB64` |
| v2 AAD | Exact UTF-8 `local-first-backup-v2` |
| v3 section AAD | Exact UTF-8 `local-first-backup-v3|` followed by that section's household ID |

V2 outer fields:
`format`, `version`, `saltB64`, `ciphertextB64`,
`meta:{householdId,createdAt,keyEpoch,kdf?}`.
Decrypted payload fields:
`snapshotJson`, `householdId`, `deviceId`, `keyEpoch`, `createdAt`.

V3 outer fields:
`format`, `version`, `saltB64`,
`meta:{createdAt,deviceId,kdf,householdIds}`,
`households:[{householdId,ciphertextB64}]`.
Each decrypted section contains:
`snapshotJson`, `householdId`, `householdName`, `deviceId`, `keyEpoch`, `createdAt`,
optional `attachmentsJson`.
One Argon2 derivation serves the whole bundle; sections have separate nonces/tags.
Names and financial rows remain inside ciphertext. IDs/count and other specified
metadata hints are public, matching RN.

Important inherited format boundary: outer metadata is **not all authenticated**.
V2 uses constant AAD; v3 authenticates the outer section household ID, not the
entire metadata object. The reader does not trust outer hints for a restore
destination: use the verified payload's ID and `expectedHouseholdId`. Corrupt
format/version/salt, wrong phrases and altered ciphertext fail; an edited
non-authenticated display hint is not cryptographically detectable by this format.
No incompatible header MAC was added.

## Public API

Import `package:symply_budget_flutter/backup/backup.dart`.

- `RecoveryPhrase.generate()` creates twelve checksum-valid words using
  `Random.secure()`. `normalize`, `isValid`, `fromEntropy`, `toEntropy` support
  contract handling and reproducible BIP39 vectors. No derived key is returned.
- `BackupPayload.forState(state:, householdId:, deviceId:, keyEpoch:, createdAt:,
  householdName: optional, attachmentsJson: optional)` captures a Flutter domain
  snapshot. The plain constructor accepts opaque snapshot strings for the codec.
- `BackupCodec().createArchive(payload, phrase: optional, kdf: optional)` returns
  `Future<CreatedBackup>` with `phrase` and serialized `json`. New phrases are
  generated when omitted. V2 refuses household names/attachments instead of
  silently dropping metadata it cannot represent; use v3 for those fields.
- `createBundle(payloads, createdAt:, deviceId:, phrase: optional, kdf: optional)`
  seals distinct nonempty household sections. `BackupKdf.mobile` is the default;
  `BackupKdf.legacy` also writes an interoperable legacy-profile file.
- `verify(json, phrase)` returns `Future<BackupVerification>` and never applies
  data. Status is `ok`, `partial`, `invalidPhrase`, `decryptFailed`, or `corrupt`.
  V2 successful results expose `payload`; v3 results expose per-section
  `sections`, each with ID, status and optional payload. A partial bundle only
  exposes authenticated successful payloads. Unsupported versions return corrupt
  with `errorCode == 'unsupported_version'`.
- `mergeRecoveredState(live:, payload:, expectedHouseholdId:)` returns a new
  `BudgetState`; the original stays unchanged. Only invoke it for an explicitly
  selected payload returned by verification. The parent owns confirmation and
  durable persistence-before-publish, exactly as with ordinary ledger edits.

## Recovery policy and interoperability limits

D-20 **live wins** is stronger than merely unioning original operation logs by
HLC. Existing live field registers, including explicit null clears, always win,
even if a backup clock is later. Live tombstones prevent resurrection. A backup
delete cannot remove an existing live record. Missing records/fields are filled
from backup operations; repeat restoration is idempotent.

RN applies a synthetic ancient stamp to recovered row fields. Dart implements
that live-wins outcome by excluding already-written live fields and preserving
live tombstones. It retains original HLCs on imported missing fields/records,
because Dart derives audit timestamps from HLCs whereas RN stores row metadata
separately. A filtered import receives a distinct deterministic UUID (SHA-256 of
the source operation and retained fields, with UUIDv4 version/variant bits), so
an altered event never reuses its original operation ID. Unfiltered operations
retain their original IDs/stamps. These are local domain import events, **not a
claim of RN operation-log or sync-wire compatibility**.

The container is interoperable in both directions, but **RN ledger bodies are
not Flutter BudgetState bodies**. RN explicitly defines `snapshotJson` as opaque.
The codec preserves such strings and attachments without interpreting them.
`mergeRecoveredState` supports only Flutter's `{schemaVersion:1,ops:[...]}`
snapshot schema, and rejects unsupported RN row snapshots instead of silently
losing expenses, savings, wishes, or other tables. A deliberate RN-data migration
adapter is required before importing real RN application rows into Flutter.
This is the remaining blocker for application-data migration, not container
cryptography. Household adoption/switching, attachment-file writes, persistence,
UI, Drive and native backup/restore journeys remain with the parent.

Other deliberate stricter reading rules: exactly 16-byte salts, valid nonempty
payload identifiers, positive integer key epoch and parseable creation date,
strict padded Base64, duplicate household IDs rejected. Only the two canonical
production KDF profiles are accepted, including the legacy fallback when metadata
is absent; arbitrary custom or malformed KDF costs are rejected before derivation.
RN's reader can attempt custom profiles and sometimes falls back on malformed
metadata. No weakened fallback is introduced here.

Keys are never logged, serialized, or returned by the codec. Owned secret-key
objects and mutable plaintext/entropy/password buffers are destroyed/cleared in
finally blocks. Dart strings and package-internal copies cannot offer guaranteed
whole-process memory zeroization; this API does not claim that property.

## Verification

**24 tests passed**, with the reverse RN gate enabled, on the Dart VM on
2026-12-03. Scoped `dart analyze --fatal-infos` reports no issues. No package
installation or dependency edits were needed.

| Evidence | Coverage |
|---|---|
| BIP39 vectors | Official zero-entropy vector, exact RN entropy mapping, real generation, normalization, invalid checksum/unknown vocabulary |
| RN → Dart | Pinned-source v2 mobile, v2 legacy with omitted KDF metadata, v3 multi-household and attachment fixtures |
| Dart → RN | Exact pinned RN readers opened Dart-produced v2/v3 and matched snapshot/attachment strings |
| AC-BACKUP-01 domain slice | Supported state roundtrip; wrong valid phrase; invalid phrase; corrupt header/salt/ciphertext; unsupported version; malformed authenticated payload |
| Damage isolation | Corrupted and renamed bundle sections fail independently, remaining household stays available |
| Recovery | Missing records/fields restored, existing live values win even against later backup timestamps, tombstones preserved, retry idempotency, wrong household and unsupported snapshot reject |

`test/backup/reference_codec.cjs` reads RN sources using `git show` at the full
pinned revision and transpiles them in memory; it does not mutate the RN checkout.
Its installed reference dependencies were `@scure/bip39 1.6.0`,
`@noble/hashes 1.8.0`, `@noble/ciphers 1.3.0`, TypeScript `6.0.3`.
Fixtures contain only labeled synthetic data and a public test mnemonic, never
real user secrets or raw derived keys.

```sh
dart analyze --fatal-infos lib/backup test/backup/backup_test.dart
flutter test --no-pub --dart-define='RN_BACKUP_REFERENCE=/Users/andreitekhtelev/Desktop/Symply Budget' --reporter expanded test/backup/backup_test.dart
dart format --output=none --set-exit-if-changed lib/backup test/backup/backup_test.dart
```

Without the define, 23 standalone tests run and the one reverse Node-reference
gate is explicitly skipped. The checked-in RN→Dart fixtures remain executable
without a checkout. Recreate fixtures, if needed:

```sh
node test/backup/reference_codec.cjs '/Users/andreitekhtelev/Desktop/Symply Budget' > test/backup/fixtures/rn.json
```

Sanitized notes for the parent's delivery journal:

- Resolved implementation defect: initial key extraction retained a view into an
  object destroyed before AES use. The setup failed with “bytes have been
  destroyed.” Copying into independently owned mutable key bytes fixed lifetime
  ownership; all final crypto and bidirectional interoperability tests passed.
- Resolved test compile error: Flutter's `setUpAll` has no timeout argument;
  removed that argument and retained per-test slow-operation timeouts.
- Resolved contract gap: archive/bundle delegates restore policy. Reading RN's
  engine revealed D-20 live-wins rather than unrestricted HLC union. Added
  later-backup-clock and missing-field regression tests and implemented filtering.
- Remaining integration blocker: RN's opaque application snapshot schema differs
  from Flutter's. A migration adapter was not invented under this bounded task.
- No raw keys were printed or included in this report/journal handoff.

Verified implementation fingerprint: `129ae88fd0bd72c8711c0c0e10b231a8c2ddd383873f3fdc2608ff749b4656a4` (SHA-256 over sorted
relative path, NUL, bytes, NUL for the backup Dart, CJS and JSON files; report and
license excluded).

## Device backup/restore service, page and native journey (2026-12-05)

Added on top of the codec (new files only; the codec above is unchanged):

| File | Role | RN source (e112797) |
|---|---|---|
| `backup_service.dart` | `BackupService`: device phrase, `createBackup`, `preview`, `apply`, `ledgerDigests`; typed `BackupFailure` | `budgetBackup.ts`, `backupPhrase.ts` |
| `backup_destinations.dart` | `BackupDestination` / `BackupLibrary`, `DeviceBackupFolder` (`<documents>/budget-backups`), `ShareBackupDestination`, file names | `backupDestinations.ts` |
| `backup_page.dart` | `BackupPage`, `RecoveryPhraseSheet`, `RestoreProgressCard` | `BudgetBackupScreen.tsx`, `RecoveryPhraseSheet.tsx`, `RestoreProgressCard.tsx` |
| `backup_composition.dart` | `openBackupPage(context, access:, households:)` and the restore hooks | — |

What is backed up: every ledger in the device vault — the active ledger
(`root.ledger`) and every parked ledger (`householdBindings.parked`: other
households and the personal budget). A ledger is the complete operation log, so
accounts, categories, month budgets, transactions (with edits and tombstones),
wishes, wish notes/links and budget settings all travel. Not backed up, as in
RN (`SNAPSHOT_OMITTED_KEYS = ops, crypto`): relay keyrings (`relayOutbox`),
inbox journals, sync checkpoints, household memberships, and the phrase itself.
Mortgage estimates are not persisted by this app (`mortgage_page.dart`:
"Standalone, unsaved"), so there is nothing to carry.

Restore rules: verify and plan first (no write); per section *merge* (live wins,
D-20) into a ledger in use, *adopt* (replace) a ledger holding only its setup
settings (RN `findEmptyLocalHousehold`), *create* the personal ledger if it is
missing, otherwise *not on this device* (join the household first). All
selected ledgers are written in one `updateDevice` (atomic encrypted-file
rename); a ledger that changed since the preview aborts the whole restore
(`changed`). The vault fails closed on I/O errors (previous snapshot kept).

Failure kinds: `invalidPhrase`, `wrongPhrase`, `notABackup`, `corruptHeader`,
`unsupportedVersion`, `truncated`, `damaged`, `nothingToRestore`, `conflict`,
`changed`, `storage`, `locked`, `nothingToBackUp`.

Tests: `test/backup/backup_service_test.dart` (multi-household round trip,
merge/adopt/create/skip, every failure kind with byte-identical vault, atomic
apply under write failure and mid-restore change, destinations),
`backup_page_test.dart` (widget flow, hook order, errors, semantics),
`backup_composition_test.dart` (real `VaultAccessController` lock + rebuild).
Native: `scripts/e2e/backup_restore_journey.py run` drives
`integration_test/android_backup_restore_test.dart` on `Budget-B`.
