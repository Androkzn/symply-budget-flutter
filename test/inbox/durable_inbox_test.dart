import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';
import 'package:symply_budget_flutter/sync/durable_inbox.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';

import '../vault/encrypted_vault_test.dart' show Fixture;

String id(int n) => '00000000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
// Opaque storage-unit fixture only. Signature/AES wire authenticity is checked
// by crypto and native gates, not inferred from these transport-shaped bytes.
RelayOp row(int seq, {int? opId, int author = 9, int byte = 1}) => RelayOp(
  SealedOpUpload(
    opId: id(opId ?? seq),
    keyEpoch: 1,
    payload: toBase64Url(List.filled(100, byte)),
  ),
  seq,
  id(author),
);
BudgetOp operation() => BudgetOp(
  opId: id(5),
  hlc: HlcClock(id(9), wallMs: 1700000000000).stamp,
  deviceId: id(9),
  memberId: id(8),
  entity: EntityKind.account,
  entityId: id(20),
  action: OpAction.upsert,
  fields: {
    'name': 'Synthetic retained account',
    'type': 'chequing',
    'openingBalance': const Money(10000),
    'archived': false,
  },
);
Matcher failure(String code) =>
    isA<InboxFailure>().having((e) => e.code, 'code', code);

class Harness {
  final io = Fixture();
  late EncryptedVault vault;
  late DurableInbox inbox;
  DurableInbox make({int hh = 3, int device = 1, int member = 2}) =>
      DurableInbox(
        vault: vault,
        householdId: id(hh),
        deviceId: id(device),
        memberId: id(member),
      );
  static Future<Harness> create() async {
    final h = Harness();
    h.vault = await h.io.open(userId: id(2));
    await h.vault.createDevice({
      'version': 1,
      'deviceId': id(1),
      'memberId': id(2),
      'ledger': BudgetState.fold([]).toJson(),
      'unrelated': {'retained': true},
    });
    h.inbox = h.make();
    addTearDown(h.vault.lock);
    return h;
  }

  Future<void> restart() async {
    await vault.lock();
    vault = await io.open(userId: id(2), restart: true);
    await vault.openDevice();
    inbox = make();
    addTearDown(vault.lock);
  }

  Future<void> stage(List<RelayOp> rows, {int after = 0, int? last}) =>
      inbox.stage(
        RelayPage(rows, false, last ?? (rows.isEmpty ? after : rows.last.seq)),
        after: after,
      );
}

void main() {
  test(
    'atomic fetched page persists opaque rows and cursor through restart',
    () async {
      final h = await Harness.create();
      await h.stage([row(5), row(9)]);
      expect(await h.inbox.cursor(), 9);
      expect((await h.inbox.pending()).map((r) => r.seq), [5, 9]);
      expect(
        h.io.snapshots.data.values.single,
        isNot(contains(row(5).sealed.payload)),
      );
      expect(h.io.snapshots.data.values.single, isNot(contains('relayInbox')));
      await h.restart();
      expect(await h.inbox.cursor(), 9);
      expect((await h.inbox.pending()).map((r) => r.sealed.payload), [
        row(5).sealed.payload,
        row(9).sealed.payload,
      ]);
      expect((await h.vault.readDevice())['unrelated'], {'retained': true});
    },
  );

  test(
    'empty page cursor stays at requested after and gaps are accepted',
    () async {
      final h = await Harness.create();
      await h.stage([row(100)]);
      await h.stage([], after: 100);
      expect(await h.inbox.cursor(), 100);
      expect(await h.inbox.pending(), hasLength(1));
      await expectLater(
        h.stage([], after: 100, last: 999),
        throwsA(failure('inbox.page')),
      );
      expect(await h.inbox.cursor(), 100);
    },
  );

  test('stale cursor response cannot overwrite later progress', () async {
    final h = await Harness.create();
    await h.stage([row(5)]);
    final before = Map.of(h.io.snapshots.data);
    await expectLater(
      h.stage([row(9)]),
      throwsA(failure('inbox.cursor_changed')),
    );
    expect(h.io.snapshots.data, before);
    await h.vault.openDevice();
    expect(await h.inbox.cursor(), 5);
  });

  test(
    'failed encrypted page write retains old cursor and old ciphertext',
    () async {
      final h = await Harness.create();
      final before = Map.of(h.io.snapshots.data);
      h.io.snapshots.failWrite = true;
      await expectLater(h.stage([row(5)]), throwsA(isA<FileSystemException>()));
      expect(h.io.snapshots.data, before);
      h.io.snapshots.failWrite = false;
      await h.restart();
      expect(await h.inbox.cursor(), 0);
      expect(await h.inbox.pending(), isEmpty);
    },
  );

  test(
    'reading an absent inbox neither initializes nor rewrites encrypted data',
    () async {
      final h = await Harness.create();
      final before = Map.of(h.io.snapshots.data);
      expect(await h.inbox.cursor(), 0);
      expect(await h.inbox.pending(), isEmpty);
      expect(await h.inbox.quarantined(), isEmpty);
      expect(h.io.snapshots.data, before);
      await h.vault.lock();
      await expectLater(h.inbox.pending(), throwsA(isA<VaultLocked>()));
      await expectLater(h.inbox.cursor(), throwsA(isA<VaultLocked>()));
      expect(h.io.snapshots.data, before);
    },
  );

  test(
    'deferred rows survive later pages rather than cursor skipping their data',
    () async {
      final h = await Harness.create();
      await h.stage([row(5)]);
      await h.stage([row(9)], after: 5);
      await h.restart();
      expect(await h.inbox.cursor(), 9);
      expect((await h.inbox.pending()).map((r) => r.seq), [5, 9]);
    },
  );

  test(
    'acknowledgement requires the operation already committed by controller',
    () async {
      final h = await Harness.create();
      await h.stage([row(5)]);
      await expectLater(
        h.inbox.acknowledge(row(5), operation()),
        throwsA(failure('inbox.operation_not_durable')),
      );
      await h.vault.openDevice();
      final controller = BudgetController(
        state: BudgetState.fold([]),
        deviceId: id(1),
        memberId: id(2),
        persist: (value) => h.vault.updateDevice((root) => {...root, ...value}),
      );
      addTearDown(controller.dispose);
      await controller.mergeRemote([operation()]);
      await h.inbox.acknowledge(row(5), operation());
      expect(await h.inbox.pending(), isEmpty);
      expect(await h.inbox.cursor(), 5);
      expect(controller.operations, hasLength(1));
    },
  );

  test(
    'restart between ledger commit and receipt removal safely replays merge',
    () async {
      final h = await Harness.create();
      await h.stage([row(5)]);
      await h.vault.updateDevice(
        (root) => {
          ...root,
          'ledger': BudgetState.fold([operation()]).toJson(),
        },
      );
      await h.restart();
      final root = await h.vault.readDevice();
      final controller = BudgetController(
        state: BudgetState.fromJson(
          Map<String, Object?>.from(root['ledger'] as Map),
        ),
        deviceId: id(1),
        memberId: id(2),
        persist: (value) => h.vault.updateDevice((root) => {...root, ...value}),
      );
      addTearDown(controller.dispose);
      await controller.mergeRemote([operation()]);
      await h.inbox.acknowledge((await h.inbox.pending()).single, operation());
      expect(controller.operations, hasLength(1));
      expect(await h.inbox.pending(), isEmpty);
    },
  );

  test(
    'quarantine retains exact opaque bytes with enum reason across restart',
    () async {
      final h = await Harness.create();
      await h.stage([row(5)]);
      await h.inbox.quarantine(row(5), InboxRejection.invalidSignature);
      await h.restart();
      expect(await h.inbox.pending(), isEmpty);
      final stored = (await h.inbox.quarantined()).single;
      expect(stored.row.sealed.payload, row(5).sealed.payload);
      expect(stored.reason, InboxRejection.invalidSignature);
      expect(await h.inbox.cursor(), 5);
    },
  );

  test(
    'changed staged ciphertext cannot be acknowledged or quarantined',
    () async {
      final h = await Harness.create();
      await h.stage([row(5)]);
      final before = Map.of(h.io.snapshots.data);
      await expectLater(
        h.inbox.quarantine(row(5, byte: 7), InboxRejection.invalidSignature),
        throwsA(failure('inbox.row_changed')),
      );
      expect(h.io.snapshots.data, before);
      await h.vault.openDevice();
      await expectLater(
        h.inbox.acknowledge(row(5, author: 7), operation()),
        throwsA(failure('inbox.operation')),
      );
      expect(await h.inbox.pending(), hasLength(1));
    },
  );

  test(
    'households remain isolated and wrong local identity cannot read inbox',
    () async {
      final h = await Harness.create();
      await h.stage([row(5)]);
      expect(await h.make(hh: 4).cursor(), 0);
      expect(await h.make(hh: 4).pending(), isEmpty);
      await expectLater(
        h.make(device: 7).pending(),
        throwsA(failure('inbox.context')),
      );
      await expectLater(
        h.make(member: 7).pending(),
        throwsA(failure('inbox.context')),
      );
      expect(await h.inbox.pending(), hasLength(1));
    },
  );

  test(
    'malformed ordering and unsupported persisted versions fail closed',
    () async {
      final h = await Harness.create();
      for (final rows in [
        [row(5), row(4)],
        [row(5), row(6, opId: 5)],
      ]) {
        await expectLater(h.stage(rows), throwsA(failure('inbox.page')));
      }
      await h.stage([row(5)]);
      await h.vault.updateDevice((root) {
        ((root['relayInbox'] as Map)[id(3)] as Map)['v'] = 99;
        return root;
      });
      final before = Map.of(h.io.snapshots.data);
      await expectLater(h.inbox.pending(), throwsA(failure('inbox.corrupted')));
      expect(h.io.snapshots.data, before);
    },
  );
}
