import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';
import 'package:symply_budget_flutter/sync/durable_outbox.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';

import '../vault/encrypted_vault_test.dart' show Fixture;

String id(int n) => '00000000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
final device = id(1), member = id(2), household = id(3);
BudgetOp op(int n, {String? name}) => BudgetOp(
  opId: id(100 + n),
  hlc: HlcClock(device).send(n).stamp,
  deviceId: device,
  memberId: member,
  entity: EntityKind.settings,
  entityId: 'settings',
  action: OpAction.upsert,
  fields: {'name': name ?? 'Synthetic operation $n'},
);
Matcher failure(String code) =>
    isA<OutboxFailure>().having((e) => e.code, 'code', code);

class Harness {
  final io = Fixture();
  late EncryptedVault vault;
  late HouseholdKey key;
  late DurableOutbox outbox;
  int signatures = 0;
  static Future<Harness> create({int used = 0}) async {
    final h = Harness();
    h.vault = await h.io.open(userId: member);
    h.key = used == 0
        ? await generateHdk(1)
        : await importHdkRaw(List.filled(32, 17), 1, messagesUsed: used);
    await h.vault.createDevice({
      'version': 1,
      'deviceId': device,
      'memberId': member,
      'ledger': BudgetState.fold([op(1), op(2), op(3)]).toJson(),
      'unrelated': {'sentinel': 'retained'},
    });
    h.outbox = h.make(h.vault);
    await h.outbox.initialize(h.key);
    addTearDown(h.vault.lock);
    return h;
  }

  DurableOutbox make(EncryptedVault v, {String? hh}) => DurableOutbox(
    vault: v,
    householdId: hh ?? household,
    deviceId: device,
    memberId: member,
  );
  // Storage-unit seam only: native ECDSA verification is proven separately by
  // the physical crypto gate. Cipher encryption here is real AES-GCM.
  Future<List<int>> sign(String handle, List<int> message) async {
    expect(handle, device);
    signatures++;
    return (await Sha512().hash(message)).bytes;
  }

  Future<DurableOutbox> restart() async {
    await vault.lock();
    vault = await io.open(userId: member, restart: true);
    await vault.openDevice();
    return make(vault);
  }
}

void main() {
  test('queued payload decrypts as exact durable operation; key and content never persist in plaintext', () async {
    final h = await Harness.create();
    final sealed = (await h.outbox.enqueue(op(1), sign: h.sign))!;
    final payload = fromBase64Url(sealed.payload);
    final key = await exportHdkRaw(h.key);
    final clear = await AesGcm.with256bits().decrypt(
      SecretBox.fromConcatenation(
        payload.sublist(0, payload.length - 64),
        nonceLength: 12,
        macLength: 16,
      ),
      secretKey: SecretKey(key),
      aad: opAad(household, 1, op(1).opId),
    );
    expect(
      canonicalJson(jsonDecode(utf8.decode(clear))),
      canonicalJson(op(1).toJson()),
    );
    expect(
      h.io.snapshots.data.values.single,
      isNot(contains('Synthetic operation')),
    );
    expect(
      h.io.snapshots.data.values.single,
      isNot(contains(toBase64Url(key))),
    );
    expect(h.io.secure.data.values.join(), isNot(contains(toBase64Url(key))));
    key.fillRange(0, key.length, 0);
    expect((await h.vault.readDevice())['unrelated'], {'sentinel': 'retained'});
  });
  test('duplicate pending operation reuses exact ciphertext without resigning or key use', () async {
    final h = await Harness.create();
    final first = await h.outbox.enqueue(op(1), sign: h.sign);
    final second = await h.outbox.enqueue(op(1), sign: h.sign);
    expect(second!.toJson(), first!.toJson());
    expect(h.signatures, 1);
    expect(await h.outbox.usage(), 1);
  });
  test('unknown send outcome survives restart with exact pending ciphertext and usage', () async {
    final h = await Harness.create();
    final first = (await h.outbox.enqueue(op(1), sign: h.sign))!;
    final next = await h.restart();
    expect((await next.pending()).single.toJson(), first.toJson());
    expect((await next.enqueue(op(1), sign: h.sign))!.toJson(), first.toJson());
    expect(await next.usage(), 1);
    expect(h.signatures, 1);
  });
  test('failed signer consumes durable reservation; retry after restart cannot reset count', () async {
    final h = await Harness.create();
    await expectLater(
      h.outbox.enqueue(
        op(1),
        sign: (_, _) async => throw StateError('sensitive callback text'),
      ),
      throwsA(
        isA<CryptoError>().having((e) => e.code, 'code', 'seal.sign_failed'),
      ),
    );
    expect(await h.outbox.usage(), 1);
    expect(await h.outbox.pending(), isEmpty);
    final next = await h.restart();
    await next.initialize(h.key);
    await next.enqueue(op(1), sign: h.sign);
    expect(await next.usage(), 2);
  });
  test('failed queue commit keeps charged reservation and ledger for restart retry', () async {
    final h = await Harness.create();
    await expectLater(
      h.outbox.enqueue(
        op(1),
        sign: (handle, bytes) async {
          h.io.snapshots.failWrite = true;
          return h.sign(handle, bytes);
        },
      ),
      throwsA(isA<FileSystemException>()),
    );
    h.io.snapshots.failWrite = false;
    final next = await h.restart();
    expect(await next.usage(), 1);
    expect(await next.pending(), isEmpty);
    await next.enqueue(op(1), sign: h.sign);
    expect(await next.usage(), 2);
    expect(
      BudgetState.fromJson(
        Map<String, Object?>.from(
          (await h.vault.readDevice())['ledger'] as Map,
        ),
      ).operations.length,
      3,
    );
  });
  test(
    'failed reservation write never calls signer or changes persisted snapshot',
    () async {
      final h = await Harness.create();
      final previous = Map<String, String>.from(h.io.snapshots.data);
      h.io.snapshots.failWrite = true;
      await expectLater(
        h.outbox.enqueue(op(1), sign: h.sign),
        throwsA(isA<FileSystemException>()),
      );
      expect(h.signatures, 0);
      expect(h.io.snapshots.data, previous);
      h.io.snapshots.failWrite = false;
      await h.vault.openDevice();
      expect(await h.outbox.usage(), 0);
    },
  );
  test('concurrent distinct operations across queue instances charge and persist both', () async {
    final h = await Harness.create();
    final other = h.make(h.vault);
    await Future.wait([
      h.outbox.enqueue(op(1), sign: h.sign),
      other.enqueue(op(2), sign: h.sign),
    ]);
    expect(await h.outbox.usage(), 2);
    expect((await h.outbox.pending()).map((e) => e.opId).toSet(), {
      op(1).opId,
      op(2).opId,
    });
  });
  test('complete receipt removes only attempted rows; acknowledged retries do not reencrypt', () async {
    final h = await Harness.create();
    final first = (await h.outbox.enqueue(op(1), sign: h.sign))!;
    final second = (await h.outbox.enqueue(op(2), sign: h.sign))!;
    await h.outbox.acknowledge([first], {first.opId: 10});
    expect((await h.outbox.pending()).single.toJson(), second.toJson());
    await h.outbox.acknowledge([first], {first.opId: 10});
    expect(await h.outbox.enqueue(op(1), sign: h.sign), isNull);
    expect(h.signatures, 2);
    expect(await h.outbox.usage(), 2);
  });
  test(
    'partial or mismatched server receipt cannot clear pending ciphertext',
    () async {
      final h = await Harness.create();
      final first = (await h.outbox.enqueue(op(1), sign: h.sign))!;
      await expectLater(
        h.outbox.acknowledge([first], {}),
        throwsA(failure('outbox.receipt')),
      );
      final changed = SealedOpUpload(
        opId: first.opId,
        keyEpoch: first.keyEpoch,
        payload: 'invalid',
      );
      await expectLater(
        h.outbox.acknowledge([changed], {first.opId: 5}),
        throwsA(failure('outbox.receipt')),
      );
      await h.vault.openDevice();
      expect((await h.outbox.pending()).single.toJson(), first.toJson());
    },
  );
  test(
    'foreign author and foreign account context cannot write queue data',
    () async {
      final h = await Harness.create();
      final before = Map<String, String>.from(h.io.snapshots.data);
      final foreign = BudgetOp(
        opId: id(999),
        hlc: HlcClock(id(9)).send(1).stamp,
        deviceId: id(9),
        memberId: member,
        entity: EntityKind.settings,
        entityId: 'settings',
        action: OpAction.upsert,
        fields: {'name': 'Foreign'},
      );
      await expectLater(
        h.outbox.enqueue(foreign, sign: h.sign),
        throwsA(failure('outbox.author')),
      );
      expect(h.io.snapshots.data, before);
      final wrong = DurableOutbox(
        vault: h.vault,
        householdId: household,
        deviceId: device,
        memberId: id(8),
      );
      await expectLater(
        wrong.initialize(h.key),
        throwsA(failure('outbox.context')),
      );
      expect(h.io.snapshots.data, before);
    },
  );
  test(
    'operation must already be durable before any encryption or signing',
    () async {
      final h = await Harness.create();
      final before = Map<String, String>.from(h.io.snapshots.data);
      await expectLater(
        h.outbox.enqueue(op(99), sign: h.sign),
        throwsA(failure('outbox.operation_not_durable')),
      );
      expect(h.signatures, 0);
      expect(h.io.snapshots.data, before);
    },
  );
  test('same operation id with different durable content cannot replace pending payload', () async {
    final h = await Harness.create();
    final first = (await h.outbox.enqueue(op(1), sign: h.sign))!;
    await h.vault.updateDevice(
      (s) => {
        ...s,
        'ledger': BudgetState.fold([op(1, name: 'Different')]).toJson(),
      },
    );
    await expectLater(
      h.outbox.enqueue(op(1, name: 'Different'), sign: h.sign),
      throwsA(failure('outbox.op_conflict')),
    );
    await h.vault.openDevice();
    expect((await h.outbox.pending()).single.toJson(), first.toJson());
    expect(h.signatures, 1);
  });
  test(
    'households isolate keys, pending rows and local usage counters',
    () async {
      final h = await Harness.create();
      final other = h.make(h.vault, hh: id(4));
      await other.initialize(await generateHdk(1));
      await h.outbox.enqueue(op(1), sign: h.sign);
      expect(await other.pending(), isEmpty);
      expect(await other.usage(), 0);
      await other.enqueue(op(2), sign: h.sign);
      expect((await h.outbox.pending()).single.opId, op(1).opId);
      expect((await other.pending()).single.opId, op(2).opId);
      expect(await other.usage(), 1);
    },
  );
  test(
    'exhausted key budget stays exhausted across same-key provisioning retry',
    () async {
      final h = await Harness.create(used: maxMessagesPerKey);
      final raw = await exportHdkRaw(h.key);
      await h.outbox.initialize(await importHdkRaw(raw, 1));
      raw.fillRange(0, raw.length, 0);
      await expectLater(
        h.outbox.enqueue(op(1), sign: h.sign),
        throwsA(failure('outbox.key_budget_exhausted')),
      );
      await h.vault.openDevice();
      expect(await h.outbox.usage(), maxMessagesPerKey);
      expect(h.signatures, 0);
    },
  );
  test(
    'authenticated unknown metadata format fails closed without rewriting it',
    () async {
      final h = await Harness.create();
      await h.vault.updateDevice((s) {
        ((s['relayOutbox'] as Map)[household] as Map)['v'] = 99;
        return s;
      });
      final before = Map<String, String>.from(h.io.snapshots.data);
      await expectLater(
        h.outbox.pending(),
        throwsA(failure('outbox.corrupted')),
      );
      expect(h.io.snapshots.data, before);
    },
  );
  test(
    'read APIs do not write snapshots and never unlock after explicit lock',
    () async {
      final h = await Harness.create();
      final before = Map<String, String>.from(h.io.snapshots.data);
      await h.outbox.pending();
      await h.outbox.usage();
      expect(h.io.snapshots.data, before);
      await h.vault.lock();
      await expectLater(h.outbox.pending(), throwsA(isA<VaultLocked>()));
      expect(h.io.snapshots.data, before);
    },
  );
  test('new epoch cannot silently replace key or pending data without rotation implementation', () async {
    final h = await Harness.create();
    await h.outbox.enqueue(op(1), sign: h.sign);
    final before = Map<String, String>.from(h.io.snapshots.data);
    await expectLater(
      h.outbox.initialize(await generateHdk(2)),
      throwsA(failure('outbox.key_conflict')),
    );
    expect(h.io.snapshots.data, before);
  });
  test(
    'explicit lock while signer waits prevents a late queue commit',
    () async {
      final h = await Harness.create();
      final entered = Completer<void>(), release = Completer<void>();
      final pending = h.outbox.enqueue(
        op(1),
        sign: (handle, bytes) async {
          entered.complete();
          await release.future;
          return h.sign(handle, bytes);
        },
      );
      await entered.future;
      await h.vault.lock();
      release.complete();
      await expectLater(pending, throwsA(isA<VaultLocked>()));
      await h.vault.openDevice();
      expect(await h.outbox.usage(), 1);
      expect(await h.outbox.pending(), isEmpty);
    },
  );

  group('durable keyring and startup discovery', () {
    Future<bool> sameKey(HouseholdKey left, HouseholdKey right) async {
      final a = await exportHdkRaw(left), b = await exportHdkRaw(right);
      try {
        return a.length == b.length &&
            List.generate(a.length, (i) => i).every((i) => a[i] == b[i]);
      } finally {
        a.fillRange(0, a.length, 0);
        b.fillRange(0, b.length, 0);
      }
    }

    test('1 staged future key survives restart without changing active queue or usage', () async {
      final h = await Harness.create();
      final pending = (await h.outbox.enqueue(op(1), sign: h.sign))!;
      final future = await generateHdk(2);
      await h.outbox.stageKey(future);
      final next = await h.restart();
      expect(await next.usage(), 1);
      expect((await next.pending()).single.toJson(), pending.toJson());
      expect((await next.keyring()).keys.toSet(), {1});
      final staged = await next.stagedKeys();
      expect(staged.keys.toSet(), {2});
      expect(await sameKey(staged[2]!, future), isTrue);
      expect(await sameKey((await next.keyring())[1]!, h.key), isTrue);
      expect(h.signatures, 1);
    });

    test(
      '2 explicit activation retains old bytes and abandoned consumed usage',
      () async {
        final h = await Harness.create(used: 4);
        await expectLater(
          h.outbox.enqueue(
            op(3),
            sign: (_, _) async => throw StateError('cancelled'),
          ),
          throwsA(
            isA<CryptoError>().having(
              (e) => e.code,
              'code',
              'seal.sign_failed',
            ),
          ),
        );
        final future = await importHdkRaw(
          List.filled(32, 29),
          3,
          messagesUsed: 7,
        );
        await h.outbox.stageKey(future);
        await h.outbox.activateKey(3);
        final next = await h.restart();
        final keys = await next.keyring();
        expect(keys.keys.toSet(), {1, 3});
        expect(keys[1]!.messagesUsed, 5);
        expect(keys[3]!.messagesUsed, 7);
        expect(await sameKey(keys[1]!, h.key), isTrue);
        expect(await sameKey(keys[3]!, future), isTrue);
        final sealed = (await next.enqueue(op(3), sign: h.sign))!;
        expect(sealed.keyEpoch, 3);
        expect(await next.usage(), 8);
        expect((await next.keyring())[1]!.messagesUsed, 5);
        expect(h.signatures, 1);
      },
    );

    test('3 unknown lower and current activation fail without rewriting stored data', () async {
      final h = await Harness.create();
      await h.outbox.stageKey(await generateHdk(3));
      await h.outbox.activateKey(3);
      for (final epoch in [99, 1, 3, 0]) {
        final before = Map<String, String>.from(h.io.snapshots.data);
        await expectLater(
          h.outbox.activateKey(epoch),
          throwsA(failure('outbox.activation')),
        );
        expect(h.io.snapshots.data, before);
        await h.vault.openDevice();
        expect((await h.outbox.keyring()).keys.toSet(), {1, 3});
      }
      // Authenticated but malformed history must not be recreated on a write.
      await h.vault.updateDevice((root) {
        (((root['relayOutbox'] as Map)[household] as Map)['keys']
                as Map)['3']['used'] =
            -1;
        return root;
      });
      final corrupt = Map<String, String>.from(h.io.snapshots.data);
      await expectLater(
        h.outbox.stageKey(await generateHdk(4)),
        throwsA(failure('outbox.corrupted')),
      );
      expect(h.io.snapshots.data, corrupt);
    });

    test('4 same epoch different key conflicts and same-key retries preserve usage', () async {
      final h = await Harness.create(used: 6);
      final future = await importHdkRaw(
        List.filled(32, 31),
        2,
        messagesUsed: 9,
      );
      await h.outbox.stageKey(future);
      final raw = await exportHdkRaw(future);
      final retry = await importHdkRaw(raw, 2);
      raw.fillRange(0, raw.length, 0);
      await h.outbox.stageKey(retry);
      await h.outbox.stageKey(h.key);
      expect((await h.outbox.stagedKeys())[2]!.messagesUsed, 9);
      expect(await h.outbox.usage(), 6);
      for (final epoch in [1, 2]) {
        final before = Map<String, String>.from(h.io.snapshots.data);
        await expectLater(
          h.outbox.stageKey(await generateHdk(epoch)),
          throwsA(failure('outbox.key_conflict')),
        );
        expect(h.io.snapshots.data, before);
        await h.vault.openDevice();
      }
      await h.outbox.activateKey(2);
      await h.outbox.stageKey(retry);
      await h.outbox.installHistoricalKey(h.key);
      expect(await h.outbox.usage(), 9);
      expect((await h.outbox.keyring())[1]!.messagesUsed, 6);
    });

    test(
      '5 late historical key installs durably without lowering current epoch',
      () async {
        final h = await Harness.create();
        await h.outbox.stageKey(await generateHdk(3));
        await h.outbox.activateKey(3);
        final late = await importHdkRaw(
          List.filled(32, 41),
          2,
          messagesUsed: 12,
        );
        await h.outbox.installHistoricalKey(late);
        final next = await h.restart();
        final keys = await next.keyring();
        expect(keys.keys.toSet(), {1, 2, 3});
        expect(await sameKey(keys[2]!, late), isTrue);
        expect(keys[2]!.messagesUsed, 12);
        final sealed = (await next.enqueue(op(1), sign: h.sign))!;
        expect(sealed.keyEpoch, 3);
        expect(await next.usage(), 1);
        final before = Map<String, String>.from(h.io.snapshots.data);
        await expectLater(
          next.installHistoricalKey(await generateHdk(4)),
          throwsA(failure('outbox.key_epoch')),
        );
        expect(h.io.snapshots.data, before);
      },
    );

    test('6 key histories isolate household device and member inside encrypted storage', () async {
      final h = await Harness.create();
      final other = h.make(h.vault, hh: id(4));
      final otherCurrent = await generateHdk(1);
      await other.initialize(otherCurrent);
      final future = await generateHdk(2), otherFuture = await generateHdk(2);
      await h.outbox.stageKey(future);
      await other.stageKey(otherFuture);
      await h.outbox.activateKey(2);
      expect((await other.keyring()).keys.toSet(), {1});
      expect(
        await sameKey((await other.stagedKeys())[2]!, otherFuture),
        isTrue,
      );
      expect(await sameKey((await h.outbox.keyring())[2]!, future), isTrue);
      for (final key in [h.key, future, otherCurrent, otherFuture]) {
        final raw = await exportHdkRaw(key);
        expect(
          h.io.snapshots.data.values.join().contains(toBase64Url(raw)),
          isFalse,
        );
        expect(
          h.io.secure.data.values.join().contains(toBase64Url(raw)),
          isFalse,
        );
        raw.fillRange(0, raw.length, 0);
      }
      for (final foreign in [
        DurableOutbox(
          vault: h.vault,
          householdId: household,
          deviceId: id(9),
          memberId: member,
        ),
        DurableOutbox(
          vault: h.vault,
          householdId: household,
          deviceId: device,
          memberId: id(9),
        ),
      ]) {
        final before = Map<String, String>.from(h.io.snapshots.data);
        await expectLater(
          foreign.keyring(),
          throwsA(failure('outbox.context')),
        );
        await expectLater(
          foreign.stageKey(await generateHdk(3)),
          throwsA(failure('outbox.context')),
        );
        expect(h.io.snapshots.data, before);
        await h.vault.openDevice();
      }
      final missing = h.make(h.vault, hh: id(5));
      await expectLater(
        missing.keyring(),
        throwsA(failure('outbox.not_initialized')),
      );
      expect((await h.vault.readDevice())['unrelated'], {
        'sentinel': 'retained',
      });
    });

    test('7 activation preserves old ciphertext and enqueue requires explicit reseal', () async {
      final h = await Harness.create();
      final old = (await h.outbox.enqueue(op(1), sign: h.sign))!;
      await h.outbox.stageKey(await generateHdk(2));
      await h.outbox.activateKey(2);
      final next = await h.restart();
      final before = Map<String, String>.from(h.io.snapshots.data);
      await expectLater(
        next.enqueue(op(1), sign: h.sign),
        throwsA(failure('outbox.reseal_required')),
      );
      expect(h.io.snapshots.data, before);
      await h.vault.openDevice();
      expect((await next.pending()).single.toJson(), old.toJson());
      expect(h.signatures, 1);
      expect(await next.usage(), 0);
      expect((await next.keyring())[1]!.messagesUsed, 1);
      expect((await next.enqueue(op(2), sign: h.sign))!.keyEpoch, 2);
      await next.acknowledge([old], {old.opId: 11});
      expect(await next.enqueue(op(1), sign: h.sign), isNull);
      expect(h.signatures, 2);
    });

    test(
      '8 keyring copies isolate buffers counters and skipped unconfirmed keys',
      () async {
        final h = await Harness.create(used: 4);
        final second = await generateHdk(2), third = await generateHdk(3);
        await h.outbox.stageKey(second);
        await h.outbox.stageKey(third);
        await h.outbox.activateKey(3);
        final next = await h.restart();
        final before = Map<String, String>.from(h.io.snapshots.data);
        final keys = await next.keyring(), staged = await next.stagedKeys();
        expect(keys.keys.toSet(), {1, 3});
        expect(staged.keys.toSet(), {2});
        for (final key in [...keys.values, ...staged.values]) {
          final exported = await exportHdkRaw(key);
          exported.fillRange(0, exported.length, 0);
          recordKeyUse(key);
        }
        final reread = await next.keyring();
        expect(await sameKey(reread[1]!, h.key), isTrue);
        expect(await sameKey(reread[3]!, third), isTrue);
        expect(await sameKey((await next.stagedKeys())[2]!, second), isTrue);
        expect(reread[1]!.messagesUsed, 4);
        expect(reread[3]!.messagesUsed, 0);
        expect((await next.stagedKeys())[2]!.messagesUsed, 0);
        expect(identical(keys[1], reread[1]), isFalse);
        expect(h.io.snapshots.data, before);
        // A skipped staged epoch requires explicit authenticated installation.
        await next.installHistoricalKey(second);
        expect((await next.keyring()).keys.toSet(), {1, 2, 3});
        expect(await next.stagedKeys(), isEmpty);
      },
    );

    test('9 read-only restart discovery includes pending receipts but not abandoned reservations', () async {
      final h = await Harness.create();
      final pending = (await h.outbox.enqueue(op(1), sign: h.sign))!;
      final sent = (await h.outbox.enqueue(op(2), sign: h.sign))!;
      await h.outbox.acknowledge([sent], {sent.opId: 10});
      await expectLater(
        h.outbox.enqueue(
          op(3),
          sign: (_, _) async => throw StateError('cancelled'),
        ),
        throwsA(
          isA<CryptoError>().having((e) => e.code, 'code', 'seal.sign_failed'),
        ),
      );
      final next = await h.restart();
      final before = Map<String, String>.from(h.io.snapshots.data);
      final ids = await next.queuedOrAcknowledgedIds();
      expect(ids, {pending.opId, sent.opId});
      expect(ids.contains(op(3).opId), isFalse);
      expect(await next.usage(), 3);
      expect(h.signatures, 2);
      expect(h.io.snapshots.data, before);
      final foreign = DurableOutbox(
        vault: h.vault,
        householdId: household,
        deviceId: device,
        memberId: id(8),
      );
      await expectLater(
        foreign.queuedOrAcknowledgedIds(),
        throwsA(failure('outbox.context')),
      );
      await h.vault.lock();
      await expectLater(
        next.queuedOrAcknowledgedIds(),
        throwsA(isA<VaultLocked>()),
      );
      await expectLater(next.keyring(), throwsA(isA<VaultLocked>()));
      await expectLater(next.stagedKeys(), throwsA(isA<VaultLocked>()));
      expect(h.io.snapshots.data, before);
      await h.vault.openDevice();
      await next.enqueue(op(3), sign: h.sign);
      expect(await next.queuedOrAcknowledgedIds(), {
        op(1).opId,
        op(2).opId,
        op(3).opId,
      });
      // Discovery validates authenticated metadata instead of masking corruption.
      for (final corrupt in ['version', 'receipt', 'key_history']) {
        final original = await h.vault.readDevice();
        await h.vault.updateDevice((root) {
          final journal = (root['relayOutbox'] as Map)[household] as Map;
          if (corrupt == 'version') {
            journal['v'] = 99;
          } else if (corrupt == 'receipt') {
            (journal['receipts'] as Map)[sent.opId]['seq'] = 0;
          } else {
            journal['keys'] = null;
          }
          return root;
        });
        final saved = Map<String, String>.from(h.io.snapshots.data);
        await expectLater(
          next.queuedOrAcknowledgedIds(),
          throwsA(failure('outbox.corrupted')),
        );
        expect(h.io.snapshots.data, saved);
        await h.vault.updateDevice((_) => original);
      }
    });
  });
}
