import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/backup/backup.dart';
import 'package:symply_budget_flutter/domain/budget.dart';

const _createdAt = '2026-12-03T12:00:00.000Z';
const _household = 'hh_synthetic';
const _device = '00000000-0000-4000-8000-000000000001';
const _member = '00000000-0000-4000-8000-000000000002';
const _account = '00000000-0000-4000-8000-000000000003';
const _extra = '00000000-0000-4000-8000-000000000004';

BudgetOp _accountOp(
  int stamp,
  String name, {
  String id = _account,
  bool deleted = false,
}) => BudgetOp(
  opId: '00000000-0000-4000-8000-${stamp.toString().padLeft(12, '0')}',
  hlc: HlcClock(_device, wallMs: stamp).stamp,
  deviceId: _device,
  memberId: _member,
  entity: EntityKind.account,
  entityId: id,
  action: deleted ? OpAction.delete : OpAction.upsert,
  fields: deleted
      ? null
      : {
          'name': name,
          'type': 'cash',
          'openingBalance': const Money(12345),
          'archived': false,
        },
);

BackupPayload _payload({
  BudgetState? state,
  String householdId = _household,
  String? name,
  String? attachments,
}) => BackupPayload.forState(
  state: state ?? BudgetState.fold([_accountOp(1000, 'Synthetic account')]),
  householdId: householdId,
  deviceId: _device,
  keyEpoch: 1,
  createdAt: _createdAt,
  householdName: name,
  attachmentsJson: attachments,
);

Map<String, Object?> _map(Object? value) =>
    Map<String, Object?>.from(value as Map);
Map<String, Object?> _copy(Object? value) =>
    _map(jsonDecode(jsonEncode(value)));
String _damageCiphertext(String ciphertext) {
  final bytes = base64Decode(ciphertext);
  bytes[12] ^= 1;
  return base64Encode(bytes);
}

void main() {
  final codec = BackupCodec();
  late Map<String, Object?> fixtures;
  late String phrase;
  late CreatedBackup createdArchive, createdBundle;
  const slow = Timeout(Duration(minutes: 5));

  setUpAll(() async {
    fixtures = _map(
      jsonDecode(File('test/backup/fixtures/rn.json').readAsStringSync()),
    );
    phrase =
        fixtures['phrase'] as String; // Public synthetic test mnemonic only.
    createdArchive = await codec.createArchive(_payload(), phrase: phrase);
    createdBundle = await codec.createBundle(
      [
        _payload(name: 'Synthetic household A', attachments: '{"blob":"AA=="}'),
        _payload(householdId: 'hh_other', name: 'Synthetic household B'),
      ],
      phrase: phrase,
      createdAt: _createdAt,
      deviceId: _device,
    );
  });

  group('BIP39 recovery phrases', () {
    test(
      'official zero entropy vector, checksum and normalized input',
      () async {
        final zero = Uint8List(16);
        final words = await RecoveryPhrase.fromEntropy(zero);
        expect(words, '${List.filled(11, 'abandon').join(' ')} about');
        expect(
          await RecoveryPhrase.toEntropy(
            '  ${words.toUpperCase().replaceAll(' ', '\n\t')}  ',
          ),
          zero,
        );
        expect(
          await RecoveryPhrase.isValid(List.filled(12, 'abandon').join(' ')),
          isFalse,
        );
        expect(
          await RecoveryPhrase.isValid(List.filled(12, 'notaword').join(' ')),
          isFalse,
        );
        expect(
          await RecoveryPhrase.isValid('twelve words without a real checksum'),
          isFalse,
        );
      },
    );
    test('generation uses twelve checksum-valid English words', () async {
      final first = await RecoveryPhrase.generate();
      final second = await RecoveryPhrase.generate();
      expect(first.split(' '), hasLength(12));
      expect(await RecoveryPhrase.isValid(first), isTrue);
      expect(await RecoveryPhrase.isValid(second), isTrue);
      expect(first, isNot(second));
    });
    test('canonical RN entropy fixture maps to the same phrase', () async {
      final entropy = [for (var i = 0; i < 16; i++) i * 17];
      expect(await RecoveryPhrase.fromEntropy(entropy), phrase);
      expect(await RecoveryPhrase.toEntropy(phrase), entropy);
    });
  });

  group('canonical RN wire interoperability', () {
    for (final profile in ['mobile', 'legacy']) {
      test(
        'decrypts RN v2 $profile fixture with exact snapshot bytes',
        () async {
          final result = await codec.verify(
            jsonEncode(fixtures[profile]),
            phrase,
          );
          expect(result.status, BackupStatus.ok);
          expect(result.version, 2);
          expect(result.payload!.toJson(bundle: false), fixtures['payload']);
        },
        timeout: slow,
      );
    }
    test('decrypts RN v3 bundle, including opaque attachments', () async {
      final result = await codec.verify(jsonEncode(fixtures['bundle']), phrase);
      expect(result.status, BackupStatus.ok);
      expect(result.version, 3);
      expect(
        result.sections
            .map((section) => section.payload!.toJson(bundle: true))
            .toList(),
        fixtures['sections'],
      );
    }, timeout: slow);

    const rnRepo = String.fromEnvironment('RN_BACKUP_REFERENCE');
    test(
      'pinned RN reader opens Dart archive and bundle',
      () async {
        final process = await Process.start('node', [
          'test/backup/reference_codec.cjs',
          rnRepo,
          '--verify-stdin',
        ]);
        final stdout = process.stdout.transform(utf8.decoder).join();
        final stderr = process.stderr.transform(utf8.decoder).join();
        process.stdin.write(
          jsonEncode({
            'archive': createdArchive.json,
            'bundle': createdBundle.json,
            'phrase': phrase,
            'snapshotJson': _payload().snapshotJson,
            'attachmentsJson': '{"blob":"AA=="}',
          }),
        );
        await process.stdin.close();
        expect(await process.exitCode, 0, reason: await stderr);
        expect(
          await stdout,
          contains('Pinned RN verified Dart archive and bundle.'),
        );
      },
      skip: rnRepo.isEmpty
          ? 'Set RN_BACKUP_REFERENCE to the RN checkout for the Node interoperability gate.'
          : false,
      timeout: slow,
    );
  });

  group('supported encrypted roundtrips', () {
    test(
      'v2 preserves supported domain data without cleartext content',
      () async {
        expect(createdArchive.json, isNot(contains('Synthetic account')));
        expect(createdArchive.json, isNot(contains('openingBalance')));
        expect(createdArchive.json, isNot(contains(phrase)));
        expect(_map(jsonDecode(createdArchive.json))['meta'], {
          'householdId': _household,
          'createdAt': _createdAt,
          'keyEpoch': 1,
          'kdf': {'t': 2, 'm': 19456, 'p': 1, 'dkLen': 32},
        });
        final result = await codec.verify(createdArchive.json, phrase);
        expect(result.status, BackupStatus.ok);
        final restored = mergeRecoveredState(
          live: BudgetState.fold([]),
          payload: result.payload!,
          expectedHouseholdId: _household,
        );
        expect(
          restored.fingerprint,
          BudgetState.fold([_accountOp(1000, 'Synthetic account')]).fingerprint,
        );
      },
      timeout: slow,
    );
    test(
      'v3 preserves household names and attachment bytes inside encryption',
      () async {
        expect(createdBundle.json, isNot(contains('Synthetic household')));
        // Exclude saltB64: it is 16 random bytes whose base64 can
        // legitimately end in "AA==" by chance (~1/16 of exports), which is
        // unrelated to whether plaintext leaked into the bundle. Checking
        // everything else (format/meta/ciphertext) still proves the
        // plaintext attachment bytes never appear outside encryption.
        final withoutSalt = _map(jsonDecode(createdBundle.json))
          ..remove('saltB64');
        expect(jsonEncode(withoutSalt), isNot(contains('AA==')));
        final result = await codec.verify(createdBundle.json, phrase);
        expect(result.status, BackupStatus.ok);
        expect(result.sections, hasLength(2));
        expect(
          result.sections.first.payload!.householdName,
          'Synthetic household A',
        );
        expect(
          result.sections.first.payload!.attachmentsJson,
          '{"blob":"AA=="}',
        );
        expect(result.sections.last.payload!.householdId, 'hh_other');
      },
      timeout: slow,
    );
    test('fresh exports have independent salt and nonce', () async {
      final another = await codec.createArchive(_payload(), phrase: phrase);
      final first = _map(jsonDecode(createdArchive.json));
      final second = _map(jsonDecode(another.json));
      expect(first['saltB64'], isNot(second['saltB64']));
      expect(
        base64Decode(first['ciphertextB64'] as String).take(12).toList(),
        isNot(
          base64Decode(second['ciphertextB64'] as String).take(12).toList(),
        ),
      );
    }, timeout: slow);
  });

  group('fail closed and isolate damaged sections', () {
    test(
      'wrong valid phrase rejects archive and all bundle sections',
      () async {
        final wrong = await RecoveryPhrase.fromEntropy(List.filled(16, 255));
        expect(
          (await codec.verify(createdArchive.json, wrong)).status,
          BackupStatus.decryptFailed,
        );
        final bundle = await codec.verify(createdBundle.json, wrong);
        expect(bundle.status, BackupStatus.decryptFailed);
        expect(
          bundle.sections.every((section) => section.payload == null),
          isTrue,
        );
      },
      timeout: slow,
    );
    test('word count alone is not a valid recovery phrase', () async {
      expect(
        (await codec.verify(
          createdArchive.json,
          List.filled(12, 'abandon').join(' '),
        )).status,
        BackupStatus.invalidPhrase,
      );
      expect(
        (await codec.verify(createdBundle.json, 'bad phrase')).status,
        BackupStatus.invalidPhrase,
      );
    });
    test(
      'corrupt headers, unsupported versions, salt and KDF reject',
      () async {
        for (final input in [
          '{',
          '[]',
          'null',
          jsonEncode({'format': 'other', 'version': 2}),
        ]) {
          expect(
            (await codec.verify(input, phrase)).status,
            BackupStatus.corrupt,
          );
        }
        for (final patch in [
          {'version': 99},
          {'saltB64': '%%%='},
          {
            'saltB64': base64Encode([1, 2]),
          },
          {
            'meta': {
              'kdf': {'t': 0, 'm': 1, 'p': 1, 'dkLen': 32},
            },
          },
          {
            'meta': {
              'kdf': {'t': 999999999, 'm': 999999999, 'p': 1, 'dkLen': 32},
            },
          },
        ]) {
          final doc = _copy(fixtures['mobile'])..addAll(patch);
          final result = await codec.verify(jsonEncode(doc), phrase);
          expect(result.status, BackupStatus.corrupt);
          expect(result.payload, isNull);
        }
        final unsupported = _copy(fixtures['mobile'])..['version'] = 99;
        expect(
          (await codec.verify(jsonEncode(unsupported), phrase)).errorCode,
          'unsupported_version',
        );
      },
    );
    test(
      'authenticated malformed plaintext is corrupt rather than wrong phrase',
      () async {
        final result = await codec.verify(
          jsonEncode(fixtures['malformedPayload']),
          phrase,
        );
        expect(result.status, BackupStatus.corrupt);
        expect(result.errorCode, 'corrupt_payload');
        expect(result.payload, isNull);
      },
      timeout: slow,
    );
    test('tampered v2 ciphertext fails authentication', () async {
      final doc = _copy(fixtures['mobile']);
      doc['ciphertextB64'] = _damageCiphertext(doc['ciphertextB64'] as String);
      final result = await codec.verify(jsonEncode(doc), phrase);
      expect(result.status, BackupStatus.decryptFailed);
      expect(result.payload, isNull);
    }, timeout: slow);
    test('v3 damage loses only its section', () async {
      final doc = _copy(fixtures['bundle']);
      final sections = doc['households'] as List;
      final damaged = sections.first as Map;
      damaged['ciphertextB64'] = _damageCiphertext(
        damaged['ciphertextB64'] as String,
      );
      final result = await codec.verify(jsonEncode(doc), phrase);
      expect(result.status, BackupStatus.partial);
      expect(result.sections.first.status, BackupStatus.decryptFailed);
      expect(result.sections.first.payload, isNull);
      expect(result.sections.last.status, BackupStatus.ok);
    }, timeout: slow);
    test('renaming v3 section fails household-bound AAD', () async {
      final doc = _copy(fixtures['bundle']);
      ((doc['households'] as List).first as Map)['householdId'] =
          'hh_substituted';
      final result = await codec.verify(jsonEncode(doc), phrase);
      expect(result.status, BackupStatus.partial);
      expect(result.sections.first.status, BackupStatus.decryptFailed);
    }, timeout: slow);
    test(
      'empty and duplicate-household bundles reject before derivation',
      () async {
        final doc = _copy(fixtures['bundle']);
        final sections = doc['households'] as List;
        sections.add(sections.first);
        expect(
          (await codec.verify(jsonEncode(doc), phrase)).status,
          BackupStatus.corrupt,
        );
        doc['households'] = [];
        expect(
          (await codec.verify(jsonEncode(doc), phrase)).status,
          BackupStatus.corrupt,
        );
        await expectLater(
          codec.createBundle(
            [],
            phrase: phrase,
            createdAt: _createdAt,
            deviceId: _device,
          ),
          throwsFormatException,
        );
        await expectLater(
          codec.createBundle(
            [_payload(name: 'A'), _payload(name: 'B')],
            phrase: phrase,
            createdAt: _createdAt,
            deviceId: _device,
          ),
          throwsFormatException,
        );
      },
    );
    test('v2 refuses metadata it cannot preserve', () async {
      await expectLater(
        codec.createArchive(_payload(name: 'Requires bundle'), phrase: phrase),
        throwsFormatException,
      );
      await expectLater(
        codec.createArchive(_payload(attachments: '{}'), phrase: phrase),
        throwsFormatException,
      );
    });
  });

  group('non-destructive domain recovery', () {
    test(
      'older backup restores missing records without losing newer live fields',
      () {
        final live = BudgetState.fold([_accountOp(3000, 'Newer live account')]);
        final backup = BudgetState.fold([
          _accountOp(1000, 'Older account'),
          _accountOp(2000, 'Missing account', id: _extra),
        ]);
        final payload = _payload(state: backup);
        final merged = mergeRecoveredState(
          live: live,
          payload: payload,
          expectedHouseholdId: _household,
        );
        expect(
          merged.view.accounts
              .firstWhere((account) => account.id == _account)
              .name,
          'Newer live account',
        );
        expect(
          merged.view.accounts
              .firstWhere((account) => account.id == _extra)
              .name,
          'Missing account',
        );
        expect(live.view.accounts, hasLength(1));
        expect(
          mergeRecoveredState(
            live: merged,
            payload: payload,
            expectedHouseholdId: _household,
          ).fingerprint,
          merged.fingerprint,
        );
      },
    );
    test('D-20 live fields win even when backup timestamps are later', () {
      final live = BudgetState.fold([_accountOp(1000, 'Live name')]);
      final backup = BudgetState.fold([
        _accountOp(9000, 'Future-dated backup'),
      ]);
      final merged = mergeRecoveredState(
        live: live,
        payload: _payload(state: backup),
        expectedHouseholdId: _household,
      );
      expect(merged.fingerprint, live.fingerprint);
    });
    test('D-20 fills missing fields without replacing live fields or op identities', () {
      final partial = BudgetOp(
        opId: '00000000-0000-4000-8000-000000000099',
        hlc: HlcClock(_device, wallMs: 1000).stamp,
        deviceId: _device,
        memberId: _member,
        entity: EntityKind.account,
        entityId: _account,
        action: OpAction.upsert,
        fields: {'name': 'Live partial name'},
      );
      final live = BudgetState.fold([partial]);
      final source = _accountOp(9000, 'Backup name');
      final payload = _payload(state: BudgetState.fold([source]));
      final merged = mergeRecoveredState(
        live: live,
        payload: payload,
        expectedHouseholdId: _household,
      );
      expect(merged.view.invalid, isEmpty);
      expect(merged.view.accounts.single.name, 'Live partial name');
      expect(merged.view.accounts.single.openingBalance, const Money(12345));
      expect(merged.operations.any((op) => op.opId == source.opId), isFalse);
      expect(
        mergeRecoveredState(
          live: merged,
          payload: payload,
          expectedHouseholdId: _household,
        ).fingerprint,
        merged.fingerprint,
      );
      expect(
        mergeRecoveredState(
          live: live,
          payload: payload,
          expectedHouseholdId: _household,
        ).fingerprint,
        merged.fingerprint,
      );
    });
    test('newer live tombstone survives older recovery operations', () {
      final live = BudgetState.fold([
        _accountOp(1000, 'Original'),
        _accountOp(3000, '', deleted: true),
      ]);
      final merged = mergeRecoveredState(
        live: live,
        payload: _payload(
          state: BudgetState.fold([_accountOp(2000, 'Older than delete')]),
        ),
        expectedHouseholdId: _household,
      );
      expect(merged.view.accounts, isEmpty);
      expect(
        merged.materialize(includeDeleted: true).accounts.single.deleted,
        isTrue,
      );
    });
    test('cross-household and unsupported RN snapshot schemas cannot overwrite live', () {
      final live = BudgetState.fold([_accountOp(3000, 'Live')]);
      expect(
        () => mergeRecoveredState(
          live: live,
          payload: _payload(),
          expectedHouseholdId: 'hh_other',
        ),
        throwsFormatException,
      );
      final rnOpaque = BackupPayload(
        snapshotJson: '{"version":1,"tables":{"spendings":[]}}',
        householdId: _household,
        deviceId: _device,
        keyEpoch: 1,
        createdAt: _createdAt,
      );
      expect(
        () => mergeRecoveredState(
          live: live,
          payload: rnOpaque,
          expectedHouseholdId: _household,
        ),
        throwsFormatException,
      );
      expect(live.view.accounts.single.name, 'Live');
    });
  });
}
