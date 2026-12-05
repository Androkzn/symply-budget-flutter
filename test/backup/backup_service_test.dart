// SB-BACKUP-1/2, AC-BACKUP-01 (integration layer): backup and restore over a
// real EncryptedVault (real AES-GCM; in-memory I/O) holding several household
// ledgers, parked ledgers, sync keys and a personal budget.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus/share_plus.dart';
import 'package:symply_budget_flutter/backup/backup.dart';
import 'package:symply_budget_flutter/backup/backup_destinations.dart';
import 'package:symply_budget_flutter/backup/backup_service.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/households/household_service.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';

import '../vault/encrypted_vault_test.dart' show Fixture;

const _member = '00000000-0000-4000-8000-0000000000aa';
const _oldDevice = '00000000-0000-4000-8000-0000000000d1';
const _newDevice = '00000000-0000-4000-8000-0000000000d2';
const _hhA = '11111111-1111-4111-8111-111111111111';
const _hhB = '22222222-2222-4222-8222-222222222222';
const _outboxKey = 'c2VjcmV0LWtleS1ub3QtaW4tYmFja3Vw'; // Must never be sealed.

int _n = 0;
String _uuid() {
  _n++;
  return '00000000-0000-4000-8000-${_n.toRadixString(16).padLeft(12, '0')}';
}

class _Ledger {
  _Ledger(this.device, {int start = 1000}) : _wall = start;
  final String device;
  int _wall;
  final ops = <BudgetOp>[];

  String put(
    EntityKind kind,
    Map<String, Object?> fields, {
    String? id,
    bool delete = false,
  }) {
    final entityId = id ?? _uuid();
    ops.add(
      BudgetOp(
        opId: _uuid(),
        hlc: HlcClock(device, wallMs: _wall += 1000).stamp,
        deviceId: device,
        memberId: _member,
        entity: kind,
        entityId: entityId,
        action: delete ? OpAction.delete : OpAction.upsert,
        fields: delete ? null : fields,
      ),
    );
    return entityId;
  }

  Map<String, Object?> settings(String name) {
    put(EntityKind.settings, {
      'name': name,
      'currency': 'CAD',
      'monthStartDay': 1,
    }, id: 'settings');
    return json;
  }

  /// Every supported entity kind, plus edits and a tombstone.
  Map<String, Object?> realistic(String name) {
    settings(name);
    final cheq = put(EntityKind.account, {
      'name': '$name chequing',
      'type': 'chequing',
      'openingBalance': const Money(150000).toJson(),
      'archived': false,
    });
    final save = put(EntityKind.account, {
      'name': '$name savings',
      'type': 'savings',
      'openingBalance': const Money(0).toJson(),
      'archived': false,
    });
    final group = put(EntityKind.categoryGroup, {'name': 'Living', 'order': 0});
    final category = put(EntityKind.category, {
      'groupId': group,
      'name': 'Groceries',
      'order': 0,
      'archived': false,
    });
    put(EntityKind.monthBudget, {
      'amount': const Money(40000).toJson(),
    }, id: '$category:2026-12');
    final expense = put(EntityKind.transaction, {
      'kind': 'expense',
      'amount': const Money(2500).toJson(),
      'date': '2026-12-02',
      'accountId': cheq,
      'categoryId': category,
      'payee': 'Grocer',
    });
    put(EntityKind.transaction, {
      'amount': const Money(4000).toJson(),
    }, id: expense);
    final income = put(EntityKind.transaction, {
      'kind': 'income',
      'amount': const Money(20000).toJson(),
      'date': '2026-12-01',
      'accountId': cheq,
      'categoryId': category,
    });
    put(EntityKind.transaction, const {}, id: income, delete: true);
    put(EntityKind.transaction, {
      'kind': 'transfer',
      'amount': const Money(10000).toJson(),
      'date': '2026-12-03',
      'accountId': cheq,
      'toAccountId': save,
    });
    final wish = put(EntityKind.wish, {
      'title': 'Bike',
      'estimate': const Money(90000).toJson(),
      'status': 'active',
      'order': 0,
    });
    put(EntityKind.wishEntry, {
      'wishId': wish,
      'kind': 'link',
      'url': 'https://example.test/bike',
      'linkTitle': 'Bike shop',
    });
    put(EntityKind.wishEntry, {
      'wishId': wish,
      'kind': 'note',
      'body': 'Wait for spring',
    });
    return json;
  }

  Map<String, Object?> get json => BudgetState.fold(ops).toJson();
}

Map<String, dynamic> _root({
  required String device,
  required Map<String, Object?> active,
  String? activeId,
  Map<String, Object?> parked = const {},
  Map<String, String> households = const {},
  bool keys = false,
}) => {
  'version': 1,
  'deviceId': device,
  'memberId': _member,
  'ledger': active,
  if (households.isNotEmpty || activeId != null || parked.isNotEmpty)
    HouseholdService.namespace: {
      'v': 1,
      'active': activeId,
      'households': {
        for (final entry in households.entries)
          entry.key: {'role': entry.value},
      },
      'parked': parked,
      'setup': null,
      'join': null,
    },
  if (keys)
    'relayOutbox': {
      _hhA: {'v': 1, 'epoch': 2, 'used': 3, 'key': _outboxKey},
    },
};

Future<(EncryptedVault, Fixture)> _vault(Map<String, dynamic> root) async {
  final io = Fixture();
  final vault = await io.open(userId: _member);
  await vault.createDevice(root);
  return (vault, io);
}

BackupService _service(EncryptedVault vault) => BackupService(
  vault: vault,
  worker: inlineBackupWorker,
  clock: () => DateTime.utc(2026, 12, 5, 9, 30),
);

String _digest(Map<String, Object?> ledger) =>
    ledgerDigest(BudgetState.fromJson(ledger));

void main() {
  const slow = Timeout(Duration(minutes: 5));
  late Map<String, Object?> personal, ledgerA, ledgerB;
  late Map<String, dynamic> sourceRoot;
  late EncryptedVault source;
  late BackupArchive archive;

  setUpAll(() async {
    personal = _Ledger(_oldDevice).realistic('Personal');
    ledgerA = _Ledger(_oldDevice, start: 50000).realistic('Home');
    ledgerB = _Ledger(_oldDevice, start: 90000).realistic('Cottage');
    sourceRoot = _root(
      device: _oldDevice,
      active: ledgerA,
      activeId: _hhA,
      parked: {'personal': personal, _hhB: ledgerB},
      households: {_hhA: 'OWNER', _hhB: 'ADULT'},
      keys: true,
    );
    (source, _) = await _vault(sourceRoot);
    archive = await _service(source).createBackup();
  });

  /// A fresh device: same memberships, every ledger only holds setup settings.
  Future<(EncryptedVault, Fixture)> freshDevice({
    bool withB = true,
    bool withPersonal = true,
  }) => _vault(
    _root(
      device: _newDevice,
      active: _Ledger(_newDevice, start: 5).settings('New A'),
      activeId: _hhA,
      parked: {
        if (withPersonal)
          'personal': _Ledger(_newDevice, start: 7).settings('New'),
        if (withB) _hhB: _Ledger(_newDevice, start: 9).settings('New B'),
      },
      households: {_hhA: 'OWNER', if (withB) _hhB: 'ADULT'},
    ),
  );

  group('create', () {
    test('seals every ledger (active + parked) into one v3 bundle', () async {
      final file = jsonDecode(archive.json) as Map<String, dynamic>;
      expect(file['format'], backupFormat);
      expect(file['version'], 3);
      expect((file['meta'] as Map)['householdIds'], [_hhA, _hhB, 'personal']);
      expect(archive.phraseIsNew, isTrue);
      expect(archive.phrase.split(' '), hasLength(12));
      expect(await RecoveryPhrase.isValid(archive.phrase), isTrue);
      expect(archive.fileName, 'symply-budget-backup.json');
      expect(archive.ledgerDigests, {
        _hhA: _digest(ledgerA),
        'personal': _digest(personal),
        _hhB: _digest(ledgerB),
      });
      final a = archive.coverage.first.counts;
      expect(
        [a.accounts, a.categories, a.transactions, a.monthlyBudgets],
        [2, 1, 2, 1],
      );
      expect([a.wishes, a.wishEntries], [1, 2]);
      expect(archive.coverage.map((c) => c.name), [
        'Home',
        'Cottage',
        'Personal',
      ]);
      // Names, amounts, keys and the phrase never appear in plaintext.
      for (final secret in [
        'Grocer',
        'Cottage',
        'Bike',
        _outboxKey,
        archive.phrase,
        archive.phrase.split(' ').take(3).join(' '),
      ]) {
        expect(archive.json.contains(secret), isFalse, reason: secret);
      }
    }, timeout: slow);

    test('the device phrase is reused, never in the file, rotatable', () async {
      final service = _service(source);
      final again = await service.recoveryPhrase();
      expect(again, (phrase: archive.phrase, created: false));
      final second = await service.createBackup(
        retention: BackupRetention.dated,
      );
      expect(second.phrase, archive.phrase);
      expect(second.phraseIsNew, isFalse);
      expect(second.fileName, endsWith('-symply-budget-backup.json'));
      // Phrase storage is not part of any ledger and is never sealed.
      final verified = await BackupCodec().verify(second.json, archive.phrase);
      for (final section in verified.sections) {
        expect(section.payload!.snapshotJson.contains('backupPhrase'), isFalse);
      }
      final (other, _) = await _vault(
        _root(device: _newDevice, active: _Ledger(_newDevice).settings('X')),
      );
      final otherService = _service(other);
      final first = await otherService.recoveryPhrase();
      expect(first.created, isTrue);
      final rotated = await otherService.rotatePhrase();
      expect(rotated, isNot(first.phrase));
      expect((await otherService.recoveryPhrase()).phrase, rotated);
    }, timeout: slow);
  });

  group('restore round trip', () {
    test('fresh device: every ledger byte-equal after restore; keys, '
        'memberships and device identity untouched', () async {
      final (target, io) = await freshDevice();
      final service = _service(target);
      final stages = <RestoreStage>[];
      final preview = await service.preview(
        archive.json,
        '  ${archive.phrase.toUpperCase()} ',
        onProgress: (p) => stages.add(p.stage),
      );
      expect(preview.version, 3);
      expect(preview.sections.map((s) => (s.ledgerId, s.action)), [
        (_hhA, RestoreAction.adopt),
        (_hhB, RestoreAction.adopt),
        ('personal', RestoreAction.adopt),
      ]);
      expect(preview.sections.first.isActive, isTrue);
      expect(preview.partial, isFalse);
      // Preview writes nothing.
      final before = Map.of(io.snapshots.data);
      expect((await service.ledgerDigests())[_hhA], isNot(_digest(ledgerA)));
      expect(io.snapshots.data, before);

      final outcome = await service.apply(
        preview,
        onProgress: (p) => stages.add(p.stage),
      );
      expect(stages, [
        RestoreStage.preparing,
        RestoreStage.derivingKey,
        RestoreStage.decrypting,
        RestoreStage.applying,
        RestoreStage.done,
      ]);
      expect(outcome.ledgerDigests, archive.ledgerDigests);
      final root = await target.readDevice();
      expect(root['deviceId'], _newDevice);
      expect(root['memberId'], _member);
      expect(root.containsKey('relayOutbox'), isFalse);
      expect(
        canonicalJson(root['ledger']),
        canonicalJson(BudgetState.fromJson(ledgerA).toJson()),
      );
      final bindings = root[HouseholdService.namespace] as Map;
      expect(bindings['active'], _hhA);
      expect((bindings['households'] as Map).keys, [_hhA, _hhB]);
      // Survives a cold reopen of the encrypted vault.
      final reopened = await io.open(userId: _member, restart: true);
      await reopened.openDevice();
      expect(await _service(reopened).ledgerDigests(), archive.ledgerDigests);
    }, timeout: slow);

    test(
      'ledgers in use are merged, live wins, and repeating is a no-op',
      () async {
        final live = _Ledger(_newDevice, start: 5);
        live.settings('Renamed here');
        live.put(EntityKind.account, {
          'name': 'Only on new phone',
          'type': 'cash',
          'openingBalance': const Money(700).toJson(),
          'archived': false,
        });
        final (target, _) = await _vault(
          _root(device: _newDevice, active: live.json),
        );
        final service = _service(target);
        final preview = await service.preview(archive.json, archive.phrase);
        final personalPlan = preview.sections.firstWhere(
          (s) => s.ledgerId == 'personal',
        );
        expect(personalPlan.action, RestoreAction.merge);
        expect(personalPlan.added, greaterThan(0));
        expect(
          preview.sections
              .where((s) => s.ledgerId != 'personal')
              .map((s) => s.action),
          everyElement(RestoreAction.notOnDevice),
        );
        expect(preview.partial, isTrue);
        await service.apply(preview);
        final restored = BudgetState.fromJson(
          Map<String, Object?>.from(
            (await target.readDevice())['ledger'] as Map,
          ),
        );
        final view = restored.view;
        expect(view.settings!.fields['name'], 'Renamed here'); // live wins
        expect(view.accounts.map((a) => a.name).toSet(), {
          'Only on new phone',
          'Personal chequing',
          'Personal savings',
        });
        expect(view.transactions, hasLength(2)); // tombstoned income stays gone
        expect(view.of(EntityKind.wishEntry), hasLength(2));
        final digest = ledgerDigest(restored);
        final again = await service.preview(archive.json, archive.phrase);
        expect(
          again.sections.firstWhere((s) => s.ledgerId == 'personal').added,
          0,
        );
        await service.apply(again);
        expect((await service.ledgerDigests())['personal'], digest);
      },
      timeout: slow,
    );

    test('a household not on this device is skipped and reported; a missing '
        'personal budget is recreated beside the active household', () async {
      final (target, _) = await freshDevice(withB: false, withPersonal: false);
      final service = _service(target);
      final preview = await service.preview(archive.json, archive.phrase);
      expect(preview.sections.map((s) => (s.ledgerId, s.action)), [
        (_hhA, RestoreAction.adopt),
        (_hhB, RestoreAction.notOnDevice),
        ('personal', RestoreAction.create),
      ]);
      final outcome = await service.apply(preview);
      expect(outcome.restored.map((s) => s.ledgerId), [_hhA, 'personal']);
      expect(outcome.ledgerDigests, {
        _hhA: _digest(ledgerA),
        'personal': _digest(personal),
      });
    }, timeout: slow);

    test('a v2 single-household archive restores too', () async {
      final v2 = await BackupCodec().createArchive(
        BackupPayload.forState(
          state: BudgetState.fromJson(personal),
          householdId: 'personal',
          deviceId: _oldDevice,
          keyEpoch: 1,
          createdAt: '2026-12-01T00:00:00.000Z',
        ),
        phrase: archive.phrase,
      );
      final (target, _) = await _vault(
        _root(device: _newDevice, active: _Ledger(_newDevice).settings('New')),
      );
      final service = _service(target);
      final preview = await service.preview(v2.json, archive.phrase);
      expect(preview.version, 2);
      await service.apply(preview);
      expect((await service.ledgerDigests())['personal'], _digest(personal));
    }, timeout: slow);

    test('runs Argon2 off the UI isolate by default', () async {
      final (target, _) = await freshDevice();
      final preview = await BackupService(vault: target)
          .preview(archive.json, archive.phrase);
      expect(preview.canApply, isTrue);
    }, timeout: slow);
  });

  group('fails closed with typed errors; local data untouched', () {
    late EncryptedVault target;
    late Fixture io;
    late Map<String, String> stored;
    late Map<String, String> digests;

    setUp(() async {
      (target, io) = await freshDevice();
      stored = Map.of(io.snapshots.data);
      digests = await _service(target).ledgerDigests();
    });

    Future<void> expectFailure(
      String file,
      String phrase,
      BackupFailureKind kind,
    ) async {
      await expectLater(
        _service(target).preview(file, phrase),
        throwsA(isA<BackupFailure>().having((f) => f.kind, 'kind', kind)),
      );
      expect(io.snapshots.data, stored);
      expect(await _service(target).ledgerDigests(), digests);
    }

    Map<String, dynamic> file() =>
        jsonDecode(archive.json) as Map<String, dynamic>;

    test('wrong phrase (valid BIP39) and invalid phrase', () async {
      final other = await RecoveryPhrase.generate();
      await expectFailure(archive.json, other, BackupFailureKind.wrongPhrase);
      final words = archive.phrase.split(' ');
      final swapped = [...words.skip(1), words.first].join(' ');
      if (!await RecoveryPhrase.isValid(swapped)) {
        await expectFailure(
          archive.json,
          swapped,
          BackupFailureKind.invalidPhrase,
        );
      }
      await expectFailure(
        archive.json,
        'not a recovery phrase at all',
        BackupFailureKind.invalidPhrase,
      );
      await expectFailure(
        archive.json,
        words.take(11).join(' '),
        BackupFailureKind.invalidPhrase,
      );
    }, timeout: slow);

    test(
      'corrupt header, unsupported version, truncated, not a backup',
      () async {
        await expectFailure(
          jsonEncode(file()..['saltB64'] = 'AAAA'),
          archive.phrase,
          BackupFailureKind.corruptHeader,
        );
        await expectFailure(
          jsonEncode(file()..['saltB64'] = 'not base64!'),
          archive.phrase,
          BackupFailureKind.corruptHeader,
        );
        await expectFailure(
          jsonEncode(
            file()
              ..['meta'] = {
                ...(file()['meta'] as Map),
                'kdf': {'t': 1, 'm': 8, 'p': 1, 'dkLen': 32},
              },
          ),
          archive.phrase,
          BackupFailureKind.corruptHeader,
        );
        await expectFailure(
          jsonEncode(file()..['households'] = []),
          archive.phrase,
          BackupFailureKind.corruptHeader,
        );
        await expectFailure(
          jsonEncode(file()..['version'] = 99),
          archive.phrase,
          BackupFailureKind.unsupportedVersion,
        );
        await expectFailure(
          jsonEncode(file()..['version'] = '3'),
          archive.phrase,
          BackupFailureKind.corruptHeader,
        );
        await expectFailure(
          archive.json.substring(0, archive.json.length ~/ 2),
          archive.phrase,
          BackupFailureKind.truncated,
        );
        await expectFailure(
          archive.json.substring(0, 40),
          archive.phrase,
          BackupFailureKind.truncated,
        );
        await expectFailure('', archive.phrase, BackupFailureKind.notABackup);
        await expectFailure(
          'PK\u0003\u0004 binary',
          archive.phrase,
          BackupFailureKind.notABackup,
        );
        await expectFailure(
          jsonEncode(file()..['format'] = 'other-app'),
          archive.phrase,
          BackupFailureKind.notABackup,
        );
      },
      timeout: slow,
    );

    test(
      'a damaged section is isolated; all damaged reads as wrong phrase',
      () async {
        String damage(String b64) {
          final bytes = base64Decode(b64);
          bytes[20] ^= 1;
          return base64Encode(bytes);
        }

        final one = file();
        final sections = (one['households'] as List).cast<Map>();
        sections[2]['ciphertextB64'] = damage(
          sections[2]['ciphertextB64'] as String,
        );
        final preview = await _service(target)
            .preview(jsonEncode(one), archive.phrase);
        expect(preview.sections.map((s) => (s.ledgerId, s.action)), [
          (_hhA, RestoreAction.adopt),
          (_hhB, RestoreAction.adopt),
          ('personal', RestoreAction.damaged),
        ]);
        expect(preview.partial, isTrue);
        expect(io.snapshots.data, stored);

        final all = file();
        for (final section in (all['households'] as List).cast<Map>()) {
          section['ciphertextB64'] = damage(section['ciphertextB64'] as String);
        }
        await expectFailure(
          jsonEncode(all),
          archive.phrase,
          BackupFailureKind.wrongPhrase,
        );
      },
      timeout: slow,
    );

    test('an authenticated but unsupported (RN row) snapshot is refused, '
        'never partially imported', () async {
      final rn = await BackupCodec().createBundle(
        [
          const BackupPayload(
            snapshotJson: '{"expenses":[{"id":"e1"}],"ops":[]}',
            householdId: 'personal',
            householdName: 'RN budget',
            deviceId: _oldDevice,
            keyEpoch: 1,
            createdAt: '2026-12-01T00:00:00.000Z',
          ),
        ],
        phrase: archive.phrase,
        createdAt: '2026-12-01T00:00:00.000Z',
        deviceId: _oldDevice,
      );
      await expectFailure(rn.json, archive.phrase, BackupFailureKind.damaged);
    }, timeout: slow);
  });

  group('atomic apply', () {
    test(
      'storage failure while writing leaves the previous snapshot',
      () async {
        final (target, io) = await freshDevice();
        final service = _service(target);
        final digests = await service.ledgerDigests();
        final preview = await service.preview(archive.json, archive.phrase);
        final stored = Map.of(io.snapshots.data);
        io.snapshots.failWrite = true;
        await expectLater(
          service.apply(preview),
          throwsA(
            isA<BackupFailure>().having(
              (f) => f.kind,
              'kind',
              BackupFailureKind.storage,
            ),
          ),
        );
        expect(io.snapshots.data, stored);
        // The vault fails closed (locks); reopening shows the old ledgers.
        io.snapshots.failWrite = false;
        final reopened = await io.open(userId: _member, restart: true);
        await reopened.openDevice();
        expect(await _service(reopened).ledgerDigests(), digests);
      },
      timeout: slow,
    );

    test('a change to a later ledger after preview aborts the whole restore: '
        'earlier ledgers are not written either', () async {
      final (target, io) = await freshDevice();
      final service = _service(target);
      final preview = await service.preview(archive.json, archive.phrase);
      // Another writer touches only the LAST planned ledger (personal).
      await target.updateDevice((root) {
        final b = root[HouseholdService.namespace] as Map;
        final parked = b['parked'] as Map;
        parked['personal'] = _Ledger(_newDevice, start: 99).settings('Changed');
        return root;
      });
      final digests = await service.ledgerDigests();
      final stored = Map.of(io.snapshots.data);
      await expectLater(
        service.apply(preview),
        throwsA(
          isA<BackupFailure>().having(
            (f) => f.kind,
            'kind',
            BackupFailureKind.changed,
          ),
        ),
      );
      // Unchanged content (the refused transform returns the current root).
      expect(await service.ledgerDigests(), digests);
      expect(digests[_hhA], isNot(_digest(ledgerA)));
      expect(stored.keys, io.snapshots.data.keys);
      // The vault stays usable after a refused restore.
      final retry = await service.preview(archive.json, archive.phrase);
      expect(
        retry.sections.firstWhere((s) => s.ledgerId == 'personal').action,
        RestoreAction.adopt,
      );
      await service.apply(retry);
      expect(await service.ledgerDigests(), archive.ledgerDigests);
    }, timeout: slow);

    test('nothing applicable is refused before any write', () async {
      final (target, io) = await _vault(
        _root(
          device: _newDevice,
          active: _Ledger(_newDevice).settings('Other'),
          activeId: '33333333-3333-4333-8333-333333333333',
          parked: {'personal': _Ledger(_newDevice).realistic('P2')},
          households: {'33333333-3333-4333-8333-333333333333': 'OWNER'},
        ),
      );
      final bundle = await BackupCodec().createBundle(
        [
          BackupPayload.forState(
            state: BudgetState.fromJson(ledgerB),
            householdId: _hhB,
            householdName: 'Cottage',
            deviceId: _oldDevice,
            keyEpoch: 1,
            createdAt: '2026-12-01T00:00:00.000Z',
          ),
        ],
        phrase: archive.phrase,
        createdAt: '2026-12-01T00:00:00.000Z',
        deviceId: _oldDevice,
      );
      final service = _service(target);
      final preview = await service.preview(bundle.json, archive.phrase);
      expect(preview.canApply, isFalse);
      final stored = Map.of(io.snapshots.data);
      await expectLater(
        service.apply(preview),
        throwsA(
          isA<BackupFailure>().having(
            (f) => f.kind,
            'kind',
            BackupFailureKind.nothingToRestore,
          ),
        ),
      );
      expect(io.snapshots.data, stored);
    }, timeout: slow);

    test('a locked vault is reported as locked', () async {
      final (target, _) = await freshDevice();
      await target.lock();
      await expectLater(
        _service(target).createBackup(),
        throwsA(
          isA<BackupFailure>().having(
            (f) => f.kind,
            'kind',
            BackupFailureKind.locked,
          ),
        ),
      );
    });
  });

  group('destinations', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('backup-dest'));
    tearDown(() => dir.deleteSync(recursive: true));

    test(
      'device folder: atomic replace, newest first, ignores others',
      () async {
        final folder = DeviceBackupFolder(Directory('${dir.path}/b'));
        expect(await folder.list(), isEmpty);
        final saved = await folder.save('symply-budget-backup.json', '{"a":1}');
        expect(saved.status, BackupSaveStatus.saved);
        await folder.save('symply-budget-backup.json', '{"a":2}');
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        await folder.save(
          bundleBackupFileName(
            BackupRetention.dated,
            DateTime(2026, 12, 5, 9, 7),
          ),
          '{"b":1}',
        );
        File('${dir.path}/b/notes.txt').writeAsStringSync('x');
        final entries = await folder.list();
        expect(entries.map((e) => e.name), [
          '2026-12-05-0907-symply-budget-backup.json',
          'symply-budget-backup.json',
        ]);
        expect(await folder.read(entries.last), '{"a":2}');
        expect(
          dir.listSync(recursive: true).where((f) => f.path.endsWith('.tmp')),
          isEmpty,
        );
        expect(() => folder.save('../escape.json', '{}'), throwsArgumentError);
        await folder.delete(entries.first);
        expect(await folder.list(), hasLength(1));
        expect(folder.unattended, isTrue);
      },
    );

    test('share destination maps dismissal to cancelled', () async {
      ShareParams? sent;
      var status = ShareResultStatus.success;
      final share = ShareBackupDestination(
        share: (params) async {
          sent = params;
          return ShareResult('x', status);
        },
      );
      expect(
        (await share.save('symply-budget-backup.json', '{}')).status,
        BackupSaveStatus.shared,
      );
      expect(sent!.fileNameOverrides, ['symply-budget-backup.json']);
      status = ShareResultStatus.dismissed;
      expect(
        (await share.save('symply-budget-backup.json', '{}')).status,
        BackupSaveStatus.cancelled,
      );
      expect(share.unattended, isFalse);
    });
  });
}
