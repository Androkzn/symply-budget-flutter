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
}
