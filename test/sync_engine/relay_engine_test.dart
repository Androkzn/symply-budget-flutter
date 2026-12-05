import 'dart:async';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';
import 'package:symply_budget_flutter/sync/durable_inbox.dart';
import 'package:symply_budget_flutter/sync/durable_outbox.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';
import 'package:symply_budget_flutter/sync/relay_engine.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';

import '../native_identity_crypto_test.dart' show peer;
import '../vault/encrypted_vault_test.dart' show Fixture;

String id(int n) => '00000000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
BudgetOp operation({
  int device = 9,
  int member = 8,
  int n = 5,
  bool partial = false,
}) => BudgetOp(
  opId: id(n),
  hlc: HlcClock(id(device), wallMs: 1700000000000, counter: n).stamp,
  deviceId: id(device),
  memberId: id(member),
  entity: EntityKind.account,
  entityId: id(20),
  action: OpAction.upsert,
  fields: partial
      ? {'name': 'Partial'}
      : {
          'name': 'Synthetic account',
          'type': 'chequing',
          'openingBalance': const Money(10000),
          'archived': false,
        },
);
List<RelayMember> directoryMembers({
  bool remote = true,
  String remoteKey = peer,
  bool own = true,
}) => [
  if (own)
    RelayMember(id(2), 'Synthetic local', 'OWNER', [
      RelayDevice(id(1), 'Local', peer, peer),
    ]),
  if (remote)
    RelayMember(id(8), 'Synthetic remote', 'ADULT', [
      RelayDevice(id(9), 'Remote', peer, remoteKey),
    ]),
];
// Deterministic callback seam for orchestration tests, NOT an ECDSA substitute
// or acceptance claim. AES encryption is real; actual P256/native verification
// is covered by the retained browser and physical device gates.
Future<List<int>> sign(String handle, List<int> message) async =>
    (await Sha512().hash(message)).bytes;
Future<bool> verify(
  List<int> message,
  List<int> signature,
  List<int> spki,
) async =>
    toBase64Url(signature) == toBase64Url((await Sha512().hash(message)).bytes);

class Relay extends Fake implements AuthenticatedRelay {
  int pulls = 0, pushes = 0;
  List<RelayMember> directory = directoryMembers();
  final bindings = <({String user, String device})>[];
  Future<RelayPage> Function(int after)? fetch;
  Future<Map<String, int>> Function(List<SealedOpUpload>)? send;
  @override
  AuthenticatedRelay forIdentity({
    required String userId,
    required String deviceId,
  }) {
    bindings.add((user: userId, device: deviceId));
    return this;
  }

  @override
  Future<List<RelayMember>> members(String id) async => directory;
  @override
  Future<RelayPage> pull(
    String id, {
    required int after,
    int limit = 500,
  }) async {
    pulls++;
    return fetch == null ? RelayPage([], false, after) : await fetch!(after);
  }

  @override
  Future<Map<String, int>> push(
    String id,
    List<SealedOpUpload> operations,
  ) async {
    pushes++;
    return send == null
        ? {
            for (var i = 0; i < operations.length; i++)
              operations[i].opId: i + 1,
          }
        : await send!(operations);
  }
}

class Harness {
  final io = Fixture();
  final relay = Relay();
  late EncryptedVault vault;
  late DurableInbox inbox;
  late DurableOutbox outbox;
  late HouseholdKey key;
  late BudgetController budget;
  late RelayEngine engine;
  Map<int, HouseholdKey> keys = {};
  int storageFailures = 0;
  bool failNextLedgerWrite = false;
  static Future<Harness> create({
    NativeVerify? verification,
    NativeSign? signing,
  }) async {
    final h = Harness();
    h.vault = await h.io.open(userId: id(2));
    h.key = await generateHdk(1);
    h.keys = {1: h.key};
    await h.vault.createDevice({
      'version': 1,
      'deviceId': id(1),
      'memberId': id(2),
      'ledger': BudgetState.fold([]).toJson(),
    });
    h.inbox = DurableInbox(
      vault: h.vault,
      householdId: id(3),
      deviceId: id(1),
      memberId: id(2),
    );
    h.outbox = DurableOutbox(
      vault: h.vault,
      householdId: id(3),
      deviceId: id(1),
      memberId: id(2),
    );
    await h.outbox.initialize(h.key);
    h.budget = BudgetController(
      state: BudgetState.fold([]),
      deviceId: id(1),
      memberId: id(2),
      persist: (value) async {
        if (h.failNextLedgerWrite) {
          h.failNextLedgerWrite = false;
          throw StateError('synthetic ledger write failure');
        }
        await h.vault.updateDevice((root) => {...root, ...value});
      },
    );
    h.engine = RelayEngine(
      budget: h.budget,
      vault: h.vault,
      inbox: h.inbox,
      outbox: h.outbox,
      relay: h.relay,
      keyring: () async => h.keys,
      sign: signing ?? sign,
      verify: verification ?? verify,
      onStorageUnavailable: () async {
        h.storageFailures++;
        if (!h.budget.locked) h.budget.lock();
      },
    );
    addTearDown(() async {
      h.budget.dispose();
      await h.vault.lock();
    });
    return h;
  }

  Future<RelayOp> sealed(BudgetOp op, {int seq = 5}) async => RelayOp(
    await sealOp(
      op: op,
      householdId: id(3),
      hdk: key,
      signingKeyHandle: op.deviceId,
      sign: sign,
    ),
    seq,
    op.deviceId,
  );
  void page(RelayOp row) => relay.fetch = (after) async => RelayPage(
    after < row.seq ? [row] : [],
    false,
    after < row.seq ? row.seq : after,
  );
}

void main() {
  test('verified remote operation is committed before durable inbox acknowledgement', () async {
    final h = await Harness.create();
    h.page(await h.sealed(operation()));
    final result = await h.engine.synchronize();
    expect(result.applied, 1);
    expect(result.received, 1);
    expect(result.deferred, 0);
    expect(h.budget.view.accounts.single.name, 'Synthetic account');
    expect(await h.inbox.pending(), isEmpty);
    expect(await h.inbox.cursor(), 5);
    expect(h.relay.bindings.single, (user: id(2), device: id(1)));
  });

  test(
    'unknown author stays encrypted and deferred without affecting ledger',
    () async {
      final h = await Harness.create();
      h.relay.directory = directoryMembers(remote: false);
      h.page(await h.sealed(operation()));
      final result = await h.engine.synchronize();
      expect(result.deferred, 1);
      expect(result.applied, 0);
      expect(h.budget.operations, isEmpty);
      expect(await h.inbox.quarantined(), isEmpty);
      expect(await h.inbox.cursor(), 5);
    },
  );

  test(
    'missing epoch remains pending and can apply after key recovery',
    () async {
      final h = await Harness.create();
      h.page(await h.sealed(operation()));
      h.keys = {};
      expect((await h.engine.synchronize()).deferred, 1);
      h.keys = {1: h.key};
      final retry = await h.engine.synchronize();
      expect(retry.received, 0);
      expect(retry.applied, 1);
      expect(await h.inbox.pending(), isEmpty);
    },
  );

  test('native verification rejection retains quarantine and publishes no plaintext', () async {
    final h = await Harness.create(verification: (_, _, _) async => false);
    final row = await h.sealed(operation());
    h.page(row);
    final result = await h.engine.synchronize();
    expect(result.quarantined, 1);
    expect(result.applied, 0);
    expect(h.budget.operations, isEmpty);
    final retained = (await h.inbox.quarantined()).single;
    expect(retained.reason, InboxRejection.invalidSignature);
    expect(retained.row.sealed.payload, row.sealed.payload);
  });

  test('signed operation with wrong directory member is quarantined', () async {
    final h = await Harness.create();
    h.page(await h.sealed(operation(member: 7)));
    expect((await h.engine.synchronize()).quarantined, 1);
    expect(
      (await h.inbox.quarantined()).single.reason,
      InboxRejection.contextMismatch,
    );
    expect(h.budget.operations, isEmpty);
  });

  test(
    'unknown POST outcome keeps exact outbox and no implicit retry',
    () async {
      final h = await Harness.create();
      final local = operation(device: 1, member: 2);
      await h.budget.mergeRemote([local]);
      await h.engine.queue([local]);
      final payload = (await h.outbox.pending()).single.payload;
      h.relay.send = (_) async =>
          throw const RelayFailure(RelayFailureKind.unavailable);
      await expectLater(h.engine.synchronize(), throwsA(isA<RelayFailure>()));
      expect(h.relay.pushes, 1);
      expect((await h.outbox.pending()).single.payload, payload);
      expect(h.budget.locked, isFalse);
      h.relay.send = null;
      expect((await h.engine.synchronize()).sent, 1);
      expect(h.relay.pushes, 2);
      expect(await h.outbox.pending(), isEmpty);
    },
  );

  test(
    'concurrent rounds share one flight and closure discards late pull',
    () async {
      final h = await Harness.create();
      final entered = Completer<void>();
      final pending = Completer<RelayPage>();
      h.relay.fetch = (_) {
        entered.complete();
        return pending.future;
      };
      final first = h.engine.synchronize();
      final second = h.engine.synchronize();
      expect(identical(first, second), isTrue);
      final failure = expectLater(first, throwsA(isA<VaultLocked>()));
      await entered.future;
      h.budget.lock();
      await h.vault.lock();
      pending.complete(RelayPage([await h.sealed(operation())], false, 5));
      await failure;
      expect(h.relay.pulls, 1);
      expect(h.budget.locked, isTrue);
      expect(h.storageFailures, 1);
      await h.vault.openDevice();
      expect(await h.inbox.pending(), isEmpty);
      expect(await h.inbox.cursor(), 0);
    },
  );

  test('revoked or mismatched local device never pulls or pushes', () async {
    final h = await Harness.create();
    h.relay.directory = directoryMembers(own: false);
    await expectLater(
      h.engine.synchronize(),
      throwsA(
        isA<RelayFailure>().having(
          (e) => e.kind,
          'kind',
          RelayFailureKind.forbidden,
        ),
      ),
    );
    expect(h.relay.pulls, 0);
    expect(h.relay.pushes, 0);
    expect(h.budget.locked, isFalse);
  });

  test('cached historical signer remains usable after author leaves active directory', () async {
    final h = await Harness.create();
    await h.engine.synchronize();
    h.relay.directory = directoryMembers(remote: false);
    h.page(await h.sealed(operation()));
    expect((await h.engine.synchronize()).applied, 1);
    expect(h.budget.operations, hasLength(1));
  });

  test('same device cannot silently change cached member identity', () async {
    final h = await Harness.create();
    await h.engine.synchronize();
    h.relay.directory = [
      directoryMembers().first,
      RelayMember(id(7), 'Changed', 'ADULT', [
        RelayDevice(id(9), 'Remote', peer, peer),
      ]),
    ];
    await expectLater(h.engine.synchronize(), throwsA(isA<VaultCorrupted>()));
    expect(h.budget.locked, isTrue);
    expect(h.storageFailures, 1);
    expect(h.relay.pulls, 1);
  });

  test('partial entity stays pending until a complete patch arrives', () async {
    final h = await Harness.create();
    final partial = await h.sealed(operation(partial: true));
    h.page(partial);
    expect((await h.engine.synchronize()).deferred, 1);
    expect(h.budget.operations, isEmpty);
    final complete = await h.sealed(operation(n: 6), seq: 9);
    h.page(complete);
    final result = await h.engine.synchronize();
    expect(result.applied, 2);
    expect(await h.inbox.pending(), isEmpty);
    expect(h.budget.operations, hasLength(2));
  });

  test(
    'closing while native signer waits prevents late outbox publication',
    () async {
      final entered = Completer<void>();
      final signed = Completer<List<int>>();
      final h = await Harness.create(
        signing: (_, message) {
          entered.complete();
          return signed.future;
        },
      );
      final local = operation(device: 1, member: 2);
      await h.budget.mergeRemote([local]);
      final queue = h.engine.queue([local]);
      final failure = expectLater(queue, throwsA(isA<VaultLocked>()));
      await entered.future;
      h.budget.lock();
      signed.complete(List.filled(64, 1));
      await failure;
      expect(await h.outbox.pending(), isEmpty);
      expect(await h.outbox.usage(), 1);
    },
  );

  group('startup recovery', () {
    test(
      'queues only durable own operations lacking pending or receipt',
      () async {
        final h = await Harness.create();
        final local = operation(device: 1, member: 2, n: 11);
        await h.budget.mergeRemote([operation(), local]);
        expect(await h.engine.recover(), 1);
        final pending = await h.outbox.pending();
        expect(pending.single.opId, local.opId);
        expect(await h.engine.recover(), 0);
        expect(
          (await h.outbox.pending()).single.payload,
          pending.single.payload,
        );
        expect(await h.outbox.usage(), 1);
        expect((await h.engine.synchronize()).sent, 1);
        expect(await h.engine.recover(), 0);
        expect(await h.outbox.usage(), 1);
        expect(h.relay.pushes, 1);
      },
    );

    test(
      'concurrent recoveries and a queue share one signature and key use',
      () async {
        final entered = Completer<void>();
        final release = Completer<void>();
        var signatures = 0;
        final h = await Harness.create(
          signing: (handle, message) async {
            signatures++;
            if (!entered.isCompleted) entered.complete();
            await release.future;
            return sign(handle, message);
          },
        );
        final local = operation(device: 1, member: 2, n: 12);
        await h.budget.mergeRemote([local]);
        final first = h.engine.recover();
        final second = h.engine.recover();
        expect(identical(first, second), isTrue);
        final queued = h.engine.queue([local]);
        await entered.future;
        release.complete();
        expect(await first, 1);
        await queued;
        expect(signatures, 1);
        expect(await h.outbox.usage(), 1);
        expect((await h.outbox.pending()).single.opId, local.opId);
        expect(await h.engine.recover(), 0);
        expect(h.relay.pulls + h.relay.pushes, 0);
      },
    );

    test(
      'closed budget recovers nothing and does not touch the queue',
      () async {
        final h = await Harness.create();
        await h.budget.mergeRemote([operation(device: 1, member: 2, n: 13)]);
        h.budget.lock();
        await expectLater(h.engine.recover(), throwsA(isA<VaultLocked>()));
        expect(await h.outbox.pending(), isEmpty);
        expect(await h.outbox.usage(), 0);
      },
    );

    test(
      'ledger operations survive a recovery after a queue write failed',
      () async {
        final h = await Harness.create(
          signing: (_, _) async =>
              throw StateError('native signer unavailable'),
        );
        final local = operation(device: 1, member: 2, n: 14);
        await h.budget.mergeRemote([local]);
        await expectLater(h.engine.recover(), throwsA(anything));
        expect(await h.outbox.pending(), isEmpty);
        expect(await h.outbox.queuedOrAcknowledgedIds(), isEmpty);
        final retry = RelayEngine(
          budget: h.budget,
          vault: h.vault,
          inbox: h.inbox,
          outbox: h.outbox,
          relay: h.relay,
          keyring: () async => h.keys,
          sign: sign,
          verify: verify,
          onStorageUnavailable: () async {},
        );
        expect(await retry.recover(), 1);
        expect((await h.outbox.pending()).single.opId, local.opId);
      },
    );
  });

  group('round bounds and partial failure', () {
    test(
      'a round pulls at most eight pages and resumes from the stored cursor',
      () async {
        final h = await Harness.create();
        final rows = [
          for (var n = 1; n <= 10; n++)
            await h.sealed(operation(n: 30 + n), seq: n),
        ];
        h.relay.fetch = (after) async {
          final next = rows.where((row) => row.seq > after).take(1).toList();
          final cursor = next.isEmpty ? after : next.single.seq;
          return RelayPage(next, cursor < rows.last.seq, cursor);
        };
        final first = await h.engine.synchronize();
        expect(h.relay.pulls, 8);
        expect(first.received, 8);
        expect(first.applied, 8);
        expect(first.moreWork, isTrue);
        expect(await h.inbox.cursor(), 8);
        final second = await h.engine.synchronize();
        expect(h.relay.pulls, 10);
        expect(second.received, 2);
        expect(second.moreWork, isFalse);
        expect(await h.inbox.cursor(), 10);
        expect(h.budget.operations, hasLength(10));
      },
    );

    test(
      'a round pushes at most 500 rows and leaves the rest pending',
      () async {
        final h = await Harness.create();
        final local = [
          for (var n = 1; n <= 501; n++)
            operation(device: 1, member: 2, n: 1000 + n),
        ];
        await h.budget.mergeRemote(local);
        expect(await h.engine.recover(), 501);
        final sizes = <int>[];
        h.relay.send = (rows) async {
          sizes.add(rows.length);
          return {for (var i = 0; i < rows.length; i++) rows[i].opId: i + 1};
        };
        final first = await h.engine.synchronize();
        expect(first.sent, 500);
        expect(first.moreWork, isTrue);
        expect(await h.outbox.pending(), hasLength(1));
        final second = await h.engine.synchronize();
        expect(second.sent, 1);
        expect(second.moreWork, isFalse);
        expect(sizes, [500, 1]);
        expect(await h.outbox.pending(), isEmpty);
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test(
      'ledger write failure after staging keeps ciphertext for the next round',
      () async {
        final h = await Harness.create();
        final row = await h.sealed(operation());
        h.page(row);
        h.failNextLedgerWrite = true;
        await expectLater(h.engine.synchronize(), throwsA(isA<StateError>()));
        expect(h.budget.operations, isEmpty);
        expect(h.budget.locked, isFalse);
        expect(h.storageFailures, 0);
        expect(await h.inbox.cursor(), 5);
        expect(
          (await h.inbox.pending()).single.sealed.payload,
          row.sealed.payload,
        );
        final retry = await h.engine.synchronize();
        expect(retry.received, 0);
        expect(retry.applied, 1);
        expect(await h.inbox.pending(), isEmpty);
        expect(h.budget.view.accounts.single.name, 'Synthetic account');
      },
    );
  });
}
