// W1 wiring invariant: after a completed join or a switch, the in-memory
// BudgetController is locked and rebuilt from the vault, so the stale one can
// never persist the previous ledger over the new household's. Real encrypted
// vault + real HouseholdService; relay and P-256 agreement are the service
// suite's synthetic seams.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/households/household_runtime.dart';
import 'package:symply_budget_flutter/households/household_service.dart';
import 'package:symply_budget_flutter/sync/sync_scheduler.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/vault_access.dart';

import '../sync_engine/relay_engine_test.dart' show id;
import '../vault/access_test.dart' show Accounts;
import '../vault/encrypted_vault_test.dart' show Fixture;
import 'household_service_test.dart';

final backend = Uri.parse('https://api.example.test');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('join then switch: the stale controller is locked and the rebuilt one '
      'writes only the active ledger; the scheduler follows it', () async {
    final server = Server();
    final owner = await Client.create(server, 0);
    final hid = (await owner.service.provision()).id;

    final peerUser = id(12), peerDevice = id(11);
    server.devices[peerDevice] = (user: peerUser, spki: spkis[1]);
    final relay = FakeRelay(server, peerUser, peerDevice);
    final io = Fixture();
    final EncryptedVault vault = await io.open(userId: peerUser);
    final access = VaultAccessController(
      accounts: Accounts(),
      open: (_) async => vault,
    );
    addTearDown(() async {
      access.dispose();
      await vault.lock();
    });
    await access.prepare(
      backend: backend,
      userId: peerUser,
      deviceId: peerDevice,
    );
    await access.createDevice('Peer budget', 'CAD');
    expect(access.phase, VaultAccessPhase.unlocked);
    await access.budget!.addAccount('Personal account', const Money(100));
    Future<String> ledger() async =>
        jsonEncode((await vault.readDevice())['ledger']);
    final personal = await ledger();

    final runtime = HouseholdRuntime(
      auth: AuthController(sessionStore: MemorySessionStore()),
      access: access,
      backend: backend,
      relay: relay,
    );
    addTearDown(runtime.dispose);
    expect(runtime.scheduler.budget, same(access.budget));
    expect(runtime.service(), isNotNull);

    final peer = HouseholdService(
      vault: vault,
      relay: relay,
      deviceId: peerDevice,
      memberId: peerUser,
      agree: agreeFor(server, peerDevice),
    );
    await peer.acceptInvite(code: (await owner.service.createInvite(hid)).code);
    await owner.service.approveJoinRequest(
      hid,
      (await owner.service.listJoinRequests(hid)).single.id,
    );
    expect(await peer.joinStatus(), JoinStatus.approved);
    final fresh = jsonEncode(BudgetState.fold([]).toJson());
    expect(await ledger(), fresh);

    final stale = access.budget!;
    await runtime.ledgerChanged();
    expect(stale.locked, isTrue);
    await expectLater(
      stale.addAccount('Stale write', const Money(1)),
      throwsStateError,
    );
    expect(await ledger(), fresh, reason: 'stale ledger never persisted');
    final current = access.budget!;
    expect(current, isNot(same(stale)));
    expect(current.operations, isEmpty);
    expect(runtime.scheduler.budget, same(current));
    await pumpEventQueue();
    // No session in this test: the factory cannot compose native callbacks,
    // so the bound household is reported unbound rather than synced.
    expect(runtime.scheduler.phase, SyncPhase.unbound);

    await current.addAccount('Household account', const Money(200));
    final household = await ledger();
    expect(
      BudgetState.fromJson(
        Map<String, Object?>.from(jsonDecode(household) as Map),
      ).operations,
      hasLength(1),
    );

    await peer.switchTo(null);
    await runtime.ledgerChanged();
    expect(current.locked, isTrue);
    expect(await ledger(), personal);
    expect(access.budget!.operations, hasLength(2));

    await peer.switchTo(hid);
    await runtime.ledgerChanged();
    expect(await ledger(), household);
    expect(access.budget!.view.accounts.single.name, 'Household account');

    await access.lock();
    expect(runtime.scheduler.budget, isNull, reason: 'locked stops sync');
  });
}
