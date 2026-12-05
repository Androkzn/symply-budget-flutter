// Physical iOS component gate: two logical clients, real HTTPS and committed
// native P256. Disconnected scheduling is not network-disabled acceptance;
// clearing/reopening a vault is not a process cold restart. No normal app writes.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/auth/native_device_identity.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';
import 'package:symply_budget_flutter/sync/durable_inbox.dart';
import 'package:symply_budget_flutter/sync/durable_outbox.dart';
import 'package:symply_budget_flutter/sync/native_crypto.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';
import 'package:symply_budget_flutter/sync/relay_engine.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';
import 'package:symply_budget_flutter/vault/local_account.dart';

const _run = String.fromEnvironment('SYMPLY_IOS_GATE_ID');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
// Previously verified synthetic normal-app scope. Refuse any other pointer.
const _normalScope =
    '0609ee264561c3036e278194b9c5a5d3b533e9569612b9e157e78ee5b4a74010';
String _stage = 'configuration';
bool _enabled = false;
final _checks = <String, bool>{
  'normalSyntheticScopeRetained': false,
  'twoRealNativeSessions': false,
  'approvedNativeEnvelopeDelivery': false,
  'initialLedgerDeliveredByEngine': false,
  'concurrentLocalEditsConverged': false,
  'reopenedQueueAndLedgerRetained': false,
  'syntheticSessionsRevoked': false,
  'normalPointerAndBudgetUnchanged': false,
};
File get _reportFile => File(
  '${Directory.systemTemp.parent.path}/Documents/symply-ios-outbox-relay-$_run.json',
);

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  unawaited(
    binding.allTestsPassed.future.then(
      (passed) => _report(passed && _complete ? 'PASS' : 'FAIL'),
    ),
  );
  testWidgets(
    'two native clients converge through durable outbox inbox and relay engine',
    (tester) async {
      final clients = <_Client>[];
      EncryptedVault? normalVault;
      try {
        _require(Platform.isIOS && RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_run));
        _require(!_reportFile.existsSync());
        final endpoint = Uri.parse(_endpoint);
        _require(
          endpoint.scheme == 'https' &&
              endpoint.host.isNotEmpty &&
              endpoint.userInfo.isEmpty &&
              !endpoint.hasQuery &&
              !endpoint.hasFragment,
        );
        // Enable before fixture reads so missing/unexpected state leaves FAIL.
        _enabled = true;
        _reach('normal-synthetic-scope');
        final accounts = ActiveVaultAccountStore();
        final selected = await accounts.read();
        _require(
          selected != null && await _hash(selected.scope) == _normalScope,
        );
        final pointerBefore = canonicalJson(selected!.toJson());
        final support = await getApplicationSupportDirectory();
        final normalFile = File(
          '${support.path}/encrypted-vaults/$_normalScope.vault',
        );
        _require(await normalFile.exists());
        final cipherBefore = await _hashBytes(await normalFile.readAsBytes());
        normalVault = await EncryptedVault.open(
          backend: selected.backend,
          userId: selected.userId,
        );
        _require(await normalVault.usesDeviceStorage);
        final normalBefore = await _hash(
          canonicalJson(await normalVault.openDevice()),
        );
        await normalVault.lock();
        _check('normalSyntheticScopeRetained');

        _reach('native-registration');
        const identity = NativeDeviceIdentity();
        _require(await identity.isSupported());
        final owner = _Client(endpoint, 'owner');
        final peer = _Client(endpoint, 'peer');
        clients.addAll([owner, peer]);
        await owner.enroll();
        await peer.enroll();
        _require(
          owner.userId != peer.userId && owner.deviceId != peer.deviceId,
        );
        _check('twoRealNativeSessions');

        _reach('household-and-pending-invite');
        _require((await owner.relay.households()).isEmpty);
        _require((await peer.relay.households()).isEmpty);
        final home = await owner.relay.createHousehold();
        _require(
          home.role == 'OWNER' &&
              home.currentKeyEpoch == 1 &&
              home.lastSeq == 0,
        );
        final ownerDirectory = await owner.relay.members(home.id);
        _require(
          ownerDirectory.length == 1 &&
              ownerDirectory.single.userId == owner.userId,
        );
        final ownerDevice = ownerDirectory.single.devices.single;
        final ownerRegistration = await identity.forAccount(
          owner.backend,
          owner.email,
        );
        _require(
          ownerDevice.id == owner.deviceId &&
              ownerDevice.signingPublicKey ==
                  ownerRegistration.signingPublicKey &&
              ownerDevice.agreementPublicKey ==
                  ownerRegistration.agreementPublicKey,
        );
        final hdk = await generateHdk(1);
        final selfEnvelope = await wrapHdkForDevice(
          hdk: hdk,
          householdId: home.id,
          recipientDeviceId: owner.deviceId,
          senderAgreementKeyHandle: owner.deviceId,
          recipientAgreementPublicKey: ownerDevice.agreementPublicKey,
          agree: owner.crypto.agree,
        );
        await owner.relay.uploadEnvelopes(home.id, [selfEnvelope]);
        final invite = await owner.relay.createInvite(home.id);
        final join = await peer.relay.acceptInvite(
          code: invite.code,
          expectedHouseholdId: home.id,
        );
        _require(join.status == 'PENDING' && join.device.id == peer.deviceId);
        // A pending requester must not obtain envelopes or encrypted history.
        for (final action in <Future<Object?> Function()>[
          () => peer.relay.envelopes(home.id),
          () => peer.relay.pull(home.id, after: 0),
        ]) {
          var denied = false;
          try {
            await action();
          } on RelayFailure catch (error) {
            denied =
                error.kind == RelayFailureKind.notFound ||
                error.kind == RelayFailureKind.forbidden;
          }
          _require(denied);
        }
        final requests = await owner.relay.joinRequests(home.id);
        _require(requests.length == 1 && requests.single.id == join.id);
        final peerRegistration = await identity.forAccount(
          peer.backend,
          peer.email,
        );
        _require(
          join.device.agreementPublicKey ==
                  peerRegistration.agreementPublicKey &&
              join.device.signingPublicKey == peerRegistration.signingPublicKey,
        );
        _reach('native-envelope-approval');
        final forPeer = await wrapHdkForDevice(
          hdk: hdk,
          householdId: home.id,
          recipientDeviceId: peer.deviceId,
          senderAgreementKeyHandle: owner.deviceId,
          recipientAgreementPublicKey: join.device.agreementPublicKey,
          agree: owner.crypto.agree,
        );
        final approved = await owner.relay.approve(home.id, join.id, [forPeer]);
        _require(approved.status == 'APPROVED');
        final envelopes = await peer.relay.envelopes(home.id);
        _require(envelopes.length == 1);
        final delivered = envelopes.single;
        _require(
          delivered.senderDeviceId == owner.deviceId &&
              delivered.upload.recipientDeviceId == peer.deviceId &&
              delivered.upload.keyEpoch == 1 &&
              delivered.upload.payload == forPeer.payload,
        );
        // Resolve the sender by device ID in the authenticated directory.
        final directory = await peer.relay.members(home.id);
        final senders = directory
            .where((member) => member.userId == owner.userId)
            .expand((member) => member.devices)
            .where((device) => device.id == delivered.senderDeviceId)
            .toList();
        _require(senders.length == 1);
        final peerHdk = await unwrapHdk(
          envelope: delivered.upload,
          householdId: home.id,
          recipientAgreementKeyHandle: peer.deviceId,
          senderAgreementPublicKey: senders.single.agreementPublicKey,
          agree: peer.crypto.agree,
        );
        await owner.bind(home.id, hdk);
        await peer.bind(home.id, peerHdk);
        _check('approvedNativeEnvelopeDelivery');

        _reach('durable-initial-owner-edits');
        final accountId = newEntityId(),
            groupId = newEntityId(),
            categoryId = newEntityId();
        await owner.budget.edit(
          entity: EntityKind.settings,
          id: 'settings',
          fields: {
            'name': 'Synthetic engine budget',
            'currency': 'CAD',
            'monthStartDay': 1,
          },
        );
        await owner.budget.edit(
          entity: EntityKind.account,
          id: accountId,
          fields: {
            'name': 'Synthetic cash',
            'type': 'cash',
            'openingBalance': const Money(10000).toJson(),
            'archived': false,
          },
        );
        await owner.budget.edit(
          entity: EntityKind.categoryGroup,
          id: groupId,
          fields: {'name': 'Synthetic everyday', 'order': 0},
        );
        await owner.budget.edit(
          entity: EntityKind.category,
          id: categoryId,
          fields: {
            'name': 'Synthetic groceries',
            'groupId': groupId,
            'order': 0,
            'archived': false,
          },
        );
        await owner.requireDurableLedger();
        _require(await owner.recoverQueue() == 4);
        final attempted = await owner.outbox.pending();
        _require(
          attempted.length == 4 &&
              owner.signatures == 4 &&
              await owner.outbox.usage() == 4,
        );
        _reach('engine-initial-push-and-native-peer-pull');
        final pushed = await owner.sync();
        _require(pushed.sent == 4 && (await owner.outbox.pending()).isEmpty);
        // Observe the real wire payload without bypassing the engine's merge.
        final wire = await owner.relay.pull(home.id, after: 0);
        _require(!wire.hasMore && wire.ops.length == 4);
        final exact = {
          for (final row in attempted) row.opId: canonicalJson(row.toJson()),
        };
        _require(
          wire.ops.every(
            (row) =>
                row.authorDeviceId == owner.deviceId &&
                exact[row.sealed.opId] == canonicalJson(row.sealed.toJson()),
          ),
        );
        final pulled = await peer.sync();
        _require(pulled.applied == 4 && peer.verifications == 4);
        await owner.sync();
        await _requireSameLedger(owner, peer);
        _require(accountBalance(peer.budget.view, accountId).minor == 10000);
        _require((await owner.outbox.queuedOrAcknowledgedIds()).length == 4);
        _check('initialLedgerDeliveredByEngine');

        _reach('disconnected-scheduling-local-edits');
        // Both edits commit before either client synchronizes. Network settings
        // remain unchanged; this is explicitly not airplane/offline acceptance.
        await peer.budget.addTransaction(
          kind: 'expense',
          amount: const Money(1234),
          accountId: accountId,
          categoryId: categoryId,
          date: '2026-12-01',
        );
        await owner.budget.edit(
          entity: EntityKind.settings,
          id: 'settings',
          fields: {'name': 'Synthetic independent revision'},
        );
        await peer.requireDurableLedger();
        await owner.requireDurableLedger();
        _require(
          peer.budget.view.transactions.length == 1 &&
              owner.budget.view.transactions.isEmpty,
        );
        _require(
          await peer.recoverQueue() == 1 && await owner.recoverQueue() == 1,
        );
        _require(peer.signatures == 1 && owner.signatures == 5);
        _reach('successive-real-engine-rounds');
        _require((await peer.sync()).sent == 1);
        _require((await owner.sync()).sent == 1);
        await peer.sync();
        await owner.sync();
        await _requireSameLedger(owner, peer);
        for (final client in clients) {
          _require(client.budget.operations.length == 6);
          _require(
            client.budget.view.settings!.name ==
                'Synthetic independent revision',
          );
          _require(accountBalance(client.budget.view, accountId).minor == 8766);
          _require(client.budget.summary('2026-12').totals.spent.minor == 1234);
          _require((await client.outbox.pending()).isEmpty);
          _require(await client.inbox.cursor() == 6);
        }
        _check('concurrentLocalEditsConverged');

        _reach('peer-key-clear-and-reopen');
        final snapshotBefore = canonicalJson(await peer.vault.readDevice());
        final ledgerBefore = await peer.ledger();
        final projectionBefore = _projection(peer.budget);
        final cursorBefore = await peer.inbox.cursor();
        final idsBefore = await peer.outbox.queuedOrAcknowledgedIds();
        final usageBefore = await peer.outbox.usage();
        final signaturesBefore = peer.signatures;
        _require(idsBefore.length == 1 && usageBefore == 1);
        await peer.reopen();
        _require(
          canonicalJson(await peer.vault.readDevice()) == snapshotBefore,
        );
        _require(
          await peer.ledger() == ledgerBefore &&
              _projection(peer.budget) == projectionBefore,
        );
        _require(await peer.inbox.cursor() == cursorBefore);
        final idsAfter = await peer.outbox.queuedOrAcknowledgedIds();
        _require(
          idsAfter.length == idsBefore.length &&
              idsAfter.containsAll(idsBefore),
        );
        _require(await peer.recoverQueue() == 0);
        _require(
          await peer.outbox.usage() == usageBefore &&
              peer.signatures == signaturesBefore,
        );
        _require((await peer.outbox.pending()).isEmpty);
        // Read/recovery did not rewrite even the encrypted metadata snapshot.
        _require(
          canonicalJson(await peer.vault.readDevice()) == snapshotBefore,
        );
        _require((await peer.outbox.keyring()).keys.single == 1);
        _check('reopenedQueueAndLedgerRetained');

        _reach('real-server-logout-both-synthetic-sessions');
        for (final client in clients) {
          await client.revokeAndCheck();
        }
        _check('syntheticSessionsRevoked');

        _reach('normal-pointer-and-budget-preserved');
        final after = await accounts.read();
        _require(
          after != null && canonicalJson(after.toJson()) == pointerBefore,
        );
        _require(
          await _hashBytes(await normalFile.readAsBytes()) == cipherBefore,
        );
        _require(
          await _hash(canonicalJson(await normalVault.openDevice())) ==
              normalBefore,
        );
        await normalVault.lock();
        _check('normalPointerAndBudgetUnchanged');
        _require(_checks.values.every((value) => value));
        _reach('assertions-complete');
      } catch (_) {
        _report('FAIL');
        fail('Native outbox relay gate failed at $_stage.');
      } finally {
        // Best-effort revocation on an incomplete run touches only these fresh
        // isolated sessions. Never delete encrypted files or native identities.
        for (final client in clients) {
          await client.close();
        }
        await normalVault?.lock();
      }
    },
    timeout: const Timeout(Duration(minutes: 6)),
  );
}

class _Client {
  _Client(Uri endpoint, this.role) {
    api = SpringAuthApi(baseUri: endpoint, client: httpClient);
    store = SecureSessionStore(
      apiBaseUri: api.baseUri,
      storage: FlutterSecureStorage(
        iOptions: IOSOptions(
          accountName: 'symply.outbox.relay.gate.$_run.$role',
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      ),
    );
    auth = AuthController(
      sessionStore: store,
      transport: api,
      deviceRegistration: (email) =>
          const NativeDeviceIdentity().forAccount(api.baseUri, email),
    );
    relay = AuthenticatedRelay(
      controller: auth,
      api: RelayApi(baseUri: api.baseUri, client: httpClient),
    );
  }
  final String role;
  final httpClient = http.Client();
  late final SpringAuthApi api;
  late final SecureSessionStore store;
  late final AuthController auth;
  late final AuthenticatedRelay relay;
  late final NativeSyncCrypto crypto;
  late EncryptedVault vault;
  BudgetController? _budget;
  BudgetController get budget => _budget!;
  late DurableOutbox outbox;
  late DurableInbox inbox;
  late RelayEngine engine;
  late String householdId;
  bool _hasVault = false;
  int signatures = 0, verifications = 0;
  Uri get backend => api.baseUri;
  String get email => 'ios-engine-$_run-$role@example.test';
  String get userId => auth.user!.id;
  String get deviceId => auth.deviceId!;

  Future<void> enroll() async {
    _reach('$role-fresh-native-session');
    _require(await store.read() == null);
    await auth.restore();
    _require(auth.status == AuthStatus.signedOut);
    final password = 'Gate-only-88!$_run-7nLpQ';
    // Exactly one registration request. Unknown outcomes fail without replay.
    await auth.register(
      displayName: 'Synthetic engine $role',
      email: email,
      password: password,
      confirmation: password,
    );
    _require(
      auth.status == AuthStatus.signedIn &&
          auth.user != null &&
          auth.deviceId != null,
    );
    final persisted = await store.read();
    _require(
      persisted != null &&
          persisted.session.user.id == userId &&
          persisted.session.deviceId == deviceId,
    );
    crypto = NativeSyncCrypto(
      backend: backend,
      email: email,
      deviceId: deviceId,
    );
    vault = await EncryptedVault.open(backend: backend, userId: userId);
    _hasVault = true;
    // A fresh real account may start empty; an unexpected retained vault must
    // never be erased or replaced with a fabricated empty restore.
    _require(await vault.status() == VaultStatus.missing);
    await vault.createDevice({
      'version': 1,
      'deviceId': deviceId,
      'memberId': userId,
      'ledger': BudgetState.fold([]).toJson(),
      '__syntheticEngineGate': {'run': _run, 'role': role},
    });
    _require(await vault.usesDeviceStorage);
  }

  Future<void> bind(String household, HouseholdKey key) async {
    householdId = household;
    outbox = DurableOutbox(
      vault: vault,
      householdId: household,
      deviceId: deviceId,
      memberId: userId,
    );
    await outbox.initialize(key);
    await _compose();
  }

  void _context(Map<String, dynamic> root) {
    final marker = root['__syntheticEngineGate'];
    _require(
      root['version'] == 1 &&
          root['deviceId'] == deviceId &&
          root['memberId'] == userId &&
          marker is Map &&
          marker['run'] == _run &&
          marker['role'] == role,
    );
  }

  Future<void> _compose() async {
    final root = await vault.readDevice();
    _context(root);
    _budget = BudgetController(
      state: BudgetState.fromJson(
        Map<String, Object?>.from(root['ledger'] as Map),
      ),
      deviceId: deviceId,
      memberId: userId,
      persist: (snapshot) => vault.updateDevice((current) {
        _context(current);
        return {...current, ...snapshot};
      }),
    );
    outbox = DurableOutbox(
      vault: vault,
      householdId: householdId,
      deviceId: deviceId,
      memberId: userId,
    );
    inbox = DurableInbox(
      vault: vault,
      householdId: householdId,
      deviceId: deviceId,
      memberId: userId,
    );
    engine = RelayEngine(
      budget: budget,
      vault: vault,
      inbox: inbox,
      outbox: outbox,
      relay: relay,
      keyring: outbox.keyring,
      sign: (handle, message) async {
        signatures++;
        return crypto.sign(handle, message);
      },
      verify: (message, signature, spki) async {
        verifications++;
        return crypto.verify(message, signature, spki);
      },
      onStorageUnavailable: () async {
        if (!budget.locked) budget.lock();
        await vault.lock();
      },
    );
  }

  Future<String> ledger() async {
    final root = await vault.readDevice();
    _context(root);
    return canonicalJson(root['ledger']);
  }

  Future<void> requireDurableLedger() async {
    _require(!budget.locked && budget.view.invalid.isEmpty);
    _require(
      await ledger() ==
          canonicalJson(BudgetState.fold(budget.operations).toJson()),
    );
  }

  Future<int> recoverQueue() async {
    await requireDurableLedger();
    final root = await vault.readDevice();
    final persisted = BudgetState.fromJson(
      Map<String, Object?>.from(root['ledger'] as Map),
    );
    final known = await outbox.queuedOrAcknowledgedIds();
    final missing = persisted.operations
        .where(
          (op) =>
              op.deviceId == deviceId &&
              op.memberId == userId &&
              !known.contains(op.opId),
        )
        .toList();
    await engine.queue(missing);
    return missing.length;
  }

  Future<RelaySyncResult> sync() async {
    final result = await engine.synchronize();
    _require(
      result.quarantined == 0 && result.deferred == 0 && !result.moreWork,
    );
    _require(
      (await inbox.pending()).isEmpty && (await inbox.quarantined()).isEmpty,
    );
    await requireDurableLedger();
    return result;
  }

  Future<void> reopen() async {
    budget.lock();
    budget.dispose();
    _budget = null;
    await vault.lock();
    var refused = false;
    try {
      await vault.readDevice();
    } on VaultLocked {
      refused = true;
    }
    _require(refused);
    vault = await EncryptedVault.open(backend: backend, userId: userId);
    final root = await vault.openDevice();
    _context(root);
    await _compose();
  }

  Future<void> revokeAndCheck() async {
    _reach('$role-real-logout');
    final stored = await store.read();
    _require(stored != null);
    await auth.signOut();
    _require(
      auth.status == AuthStatus.signedOut &&
          auth.user == null &&
          await store.read() == null,
    );
    final response = await httpClient
        .get(
          backend.replace(path: '${backend.path}/me'),
          headers: {'Authorization': 'Bearer ${stored!.session.accessToken}'},
        )
        .timeout(const Duration(seconds: 10));
    _require(response.statusCode == 401);
    var denied = false;
    try {
      await relay.households();
    } on RelayFailure catch (error) {
      denied = error.kind == RelayFailureKind.unauthenticated;
    }
    _require(denied);
  }

  Future<void> close() async {
    try {
      if (auth.status == AuthStatus.signedIn) await auth.signOut();
    } catch (_) {
      // FAIL remains bounded and sanitized even if cleanup is unavailable.
    }
    _budget?.dispose();
    if (_hasVault) await vault.lock();
    auth.dispose();
    httpClient.close();
  }
}

Future<void> _requireSameLedger(_Client owner, _Client peer) async {
  await owner.requireDurableLedger();
  await peer.requireDurableLedger();
  _require(await owner.ledger() == await peer.ledger());
  _require(_projection(owner.budget) == _projection(peer.budget));
}

String _projection(BudgetController budget) => canonicalJson(
  budget.view.entities.map((entity) => entity.toJson()).toList(),
);

void _require(bool condition) {
  if (!condition) throw StateError('Native engine check failed.');
}

Future<String> _hash(String value) => _hashBytes(utf8.encode(value));
Future<String> _hashBytes(List<int> value) async =>
    (await Sha256().hash(value)).bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
bool get _complete =>
    _stage == 'assertions-complete' && _checks.values.every((value) => value);
void _check(String name) {
  _require(_checks.containsKey(name));
  _checks[name] = true;
  _reach(name);
}

void _reach(String stage) {
  _stage = stage;
  _report('RUNNING');
}

void _report(String verdict) {
  if (!_enabled) return;
  final temp = File('${_reportFile.path}.tmp');
  temp.writeAsStringSync(
    jsonEncode({
      'runId': _run,
      'pid': pid,
      'stage': _stage,
      'verdict': verdict == 'PASS' && !_complete ? 'FAIL' : verdict,
      'checks': _checks,
    }),
    flush: true,
  );
  temp.renameSync(_reportFile.path);
}
