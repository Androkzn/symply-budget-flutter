// Opt-in REAL isolated Spring API + real Node/OpenSSL provider + Dart seal,
// envelope and projection code. This is not the native/airplane UI gate.
// flutter test --no-pub --dart-define=SYMPLY_RELAY_API_BASE_URL=http://localhost:18080/v1
//   --dart-define=SYMPLY_RELAY_GATE_ID=<fresh-id> test/sync/live_relay_test.dart
// No mocked HTTP, plaintext/key logs or production endpoints.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/domain/budget_controller.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';

const endpoint = String.fromEnvironment('SYMPLY_RELAY_API_BASE_URL');
const runId = String.fromEnvironment('SYMPLY_RELAY_GATE_ID');
const evidencePath = String.fromEnvironment('SYMPLY_RELAY_GATE_EVIDENCE');
const databaseContainer = String.fromEnvironment('SYMPLY_RELAY_DB_CONTAINER');
const apiContainer = String.fromEnvironment('SYMPLY_RELAY_API_CONTAINER');
String stage = 'configuration';
final checks = <String, bool>{};

void require(bool value) {
  if (!value) throw StateError('Live relay check failed at $stage.');
}

void reach(String value) {
  stage = value;
  report('RUNNING');
}

void report(String verdict) {
  if (evidencePath.isEmpty) return;
  final file = File(evidencePath);
  file.parent.createSync(recursive: true);
  File('$evidencePath.tmp')
    ..writeAsStringSync(
      jsonEncode({
        'runId': runId,
        'pid': pid,
        'verdict': verdict,
        'stage': stage,
        'checks': checks,
        'api': 'isolated-spring',
        'crypto': 'Dart AEAD/HKDF + Node/OpenSSL P256',
        'airplaneMode': 'not-observed',
      }),
      flush: true,
    )
    ..renameSync(evidencePath);
}

class RealCrypto {
  RealCrypto._(this.process) {
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          try {
            final row = jsonDecode(line) as Map;
            final pending = _pending.remove(row['id']);
            if (row['ok'] == true) {
              pending?.complete(row['value']);
            } else {
              pending?.completeError(
                StateError('Reference crypto operation failed.'),
              );
            }
          } catch (_) {
            for (final value in _pending.values) {
              if (!value.isCompleted) {
                value.completeError(
                  StateError('Reference crypto protocol failed.'),
                );
              }
            }
            _pending.clear();
          }
        });
    // Node catches operation errors. Never forward provider diagnostics.
    process.stderr.drain<void>();
  }
  final Process process;
  final _pending = <int, Completer<Object?>>{};
  int _id = 0;
  static Future<RealCrypto> start() async =>
      RealCrypto._(await Process.start('node', ['test/sync/node_crypto.cjs']));
  Future<Object?> request(String method, Map<String, Object?> fields) async {
    final id = ++_id;
    final pending = Completer<Object?>();
    _pending[id] = pending;
    process.stdin.writeln(jsonEncode({'id': id, 'method': method, ...fields}));
    return pending.future.timeout(const Duration(seconds: 10));
  }

  Future<List<int>> sign(String handle, List<int> message) async =>
      fromBase64Url(
        await request('sign', {
          'account': handle,
          'message': toBase64Url(message),
        }) as String,
      );
  Future<List<int>> agree(String handle, List<int> publicKey) async =>
      fromBase64Url(
        await request('agree', {
          'account': handle,
          'publicKey': toBase64Url(publicKey),
        }) as String,
      );
  Future<bool> verify(
    List<int> message,
    List<int> signature,
    List<int> publicKey,
  ) async => await request('verify', {
    'message': toBase64Url(message),
    'signature': toBase64Url(signature),
    'publicKey': toBase64Url(publicKey),
  }) as bool;
  Future<void> close() async {
    await process.stdin.close();
    try {
      await process.exitCode.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      process.kill();
    }
  }
}

void main() {
  test(
    'isolated live household authorization, key delivery and two-writer encrypted convergence',
    () async {
      try {
        require(RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(runId));
        final uri = Uri.parse(endpoint);
        require(const {'localhost', '127.0.0.1', '::1'}.contains(uri.host));
        final client = http.Client();
        addTearDown(client.close);
        final auth = SpringAuthApi(baseUri: uri, client: client);
        final api = RelayApi(baseUri: uri, client: client);
        final crypto = await RealCrypto.start();
        addTearDown(crypto.close);
        Future<Session> enroll(String handle) async {
          final keys = Map<String, Object?>.from(
            await crypto.request('create', {'account': handle}) as Map,
          );
          final email = 'relay-$runId-$handle@example.test';
          final password = 'Gate-Only88!$runId-7nLpQ';
          await auth.register(
            email: email,
            password: password,
            displayName: 'Relay acceptance $handle',
          );
          return auth.signIn(
            email: email,
            password: password,
            device: DeviceRegistration(
              name: 'Synthetic relay $handle',
              agreementPublicKey: keys['agreement'] as String,
              signingPublicKey: keys['signing'] as String,
            ),
          );
        }

        reach('real-enrollment');
        final owner = await enroll('owner');
        final peer = await enroll('peer');
        checks['twoRealEnrolledAccounts'] = true;
        reach('create-households');
        final home = await api.createHousehold(owner.accessToken);
        final otherHome = await api.createHousehold(peer.accessToken);
        require(home.id != otherHome.id);
        require((await api.households(owner.accessToken)).single.id == home.id);
        checks['householdCreation'] = true;

        final hdk = await generateHdk(1);
        final ownerDirectory = await api.members(owner.accessToken, home.id);
        final ownerDevice = ownerDirectory.single.devices.single;
        final selfEnvelope = await wrapHdkForDevice(
          hdk: hdk,
          householdId: home.id,
          recipientDeviceId: owner.deviceId,
          senderAgreementKeyHandle: 'owner',
          recipientAgreementPublicKey: ownerDevice.agreementPublicKey,
          agree: crypto.agree,
        );
        await api.uploadEnvelopes(owner.accessToken, home.id, [selfEnvelope]);
        final accountId = newEntityId(),
            groupId = newEntityId(),
            categoryId = newEntityId();
        var ownerClock = HlcClock(owner.deviceId);
        BudgetOp operation(
          Session session,
          EntityKind entity,
          String id,
          Map<String, Object?> fields,
        ) {
          final clock = session.deviceId == owner.deviceId
              ? (ownerClock = ownerClock.send(
                  DateTime.now().millisecondsSinceEpoch,
                ))
              : HlcClock(session.deviceId)
                    .send(DateTime.now().millisecondsSinceEpoch);
          return BudgetOp(
            opId: newEntityId(),
            hlc: clock.stamp,
            deviceId: session.deviceId,
            memberId: session.user.id,
            entity: entity,
            entityId: id,
            action: OpAction.upsert,
            fields: fields,
          );
        }

        final initial = [
          operation(owner, EntityKind.settings, 'settings', {
            'name': 'Synthetic relay budget',
            'currency': 'CAD',
            'monthStartDay': 1,
          }),
          operation(owner, EntityKind.account, accountId, {
            'name': 'Synthetic cash',
            'type': 'cash',
            'openingBalance': const Money(10000).toJson(),
            'archived': false,
          }),
          operation(owner, EntityKind.categoryGroup, groupId, {
            'name': 'Everyday',
            'order': 0,
          }),
          operation(owner, EntityKind.category, categoryId, {
            'name': 'Synthetic groceries',
            'groupId': groupId,
            'order': 0,
            'archived': false,
          }),
        ];
        final ownerInitial = BudgetState.fold(initial);
        require(ownerInitial.view.invalid.isEmpty);
        final initialSealed = <SealedOpUpload>[];
        for (final op in initial) {
          initialSealed.add(
            await sealOp(
              op: op,
              householdId: home.id,
              hdk: hdk,
              signingKeyHandle: 'owner',
              sign: crypto.sign,
            ),
          );
        }
        reach('cross-household-denial');
        final crossActions = <Future<Object?> Function()>[
          () => api.household(owner.accessToken, otherHome.id),
          () => api.members(owner.accessToken, otherHome.id),
          () => api.envelopes(owner.accessToken, otherHome.id),
          () => api.invites(owner.accessToken, otherHome.id),
          () => api.joinRequests(owner.accessToken, otherHome.id),
          () => api.pull(owner.accessToken, otherHome.id, after: 0),
          () => api.push(owner.accessToken, otherHome.id, initialSealed),
          () => api.createInvite(owner.accessToken, otherHome.id),
          () => api.advanceEpoch(owner.accessToken, otherHome.id, 2),
        ];
        for (final action in crossActions) {
          var denied = false;
          try {
            await action();
          } on RelayFailure catch (error) {
            denied =
                error.kind == RelayFailureKind.notFound ||
                error.kind == RelayFailureKind.forbidden;
          }
          require(denied);
        }
        checks['crossHouseholdNineRoutesDenied'] = true;
        reach('upload-encrypted-history');
        final accepted = await api.push(
          owner.accessToken,
          home.id,
          initialSealed,
        );
        final repeated = await api.push(
          owner.accessToken,
          home.id,
          initialSealed,
        );
        require(canonicalJson(accepted) == canonicalJson(repeated));
        checks['idempotentPush'] = true;
        reach('invite-pending');
        final invite = await api.createInvite(owner.accessToken, home.id);
        final join = await api.acceptInvite(
          peer.accessToken,
          code: invite.code,
        );
        require(join.status == 'PENDING' && join.device.id == peer.deviceId);
        var pendingDenied = false;
        try {
          await api.pull(peer.accessToken, home.id, after: 0);
        } on RelayFailure catch (error) {
          pendingDenied = error.kind == RelayFailureKind.notFound;
        }
        require(pendingDenied);
        final pending = await api.joinRequests(owner.accessToken, home.id);
        require(
          pending.single.id == join.id &&
              pending.single.device.id == peer.deviceId,
        );
        reach('approve-key-delivery');
        final forPeer = await wrapHdkForDevice(
          hdk: hdk,
          householdId: home.id,
          recipientDeviceId: peer.deviceId,
          senderAgreementKeyHandle: 'owner',
          recipientAgreementPublicKey: join.device.agreementPublicKey,
          agree: crypto.agree,
        );
        final approved = await api.approve(
          owner.accessToken,
          home.id,
          join.id,
          [forPeer],
        );
        require(approved.status == 'APPROVED');
        final envelopes = await api.envelopes(peer.accessToken, home.id);
        require(
          envelopes.single.upload.recipientDeviceId == peer.deviceId &&
              envelopes.single.senderDeviceId == owner.deviceId,
        );
        final peerHdk = await unwrapHdk(
          envelope: envelopes.single.upload,
          householdId: home.id,
          recipientAgreementKeyHandle: 'peer',
          senderAgreementPublicKey: ownerDevice.agreementPublicKey,
          agree: crypto.agree,
        );
        checks['approvalAndNativeFormatKeyDelivery'] = true;
        reach('adult-role-denial');
        for (final action in <Future<Object?> Function()>[
          () => api.createInvite(peer.accessToken, home.id),
          () => api.joinRequests(peer.accessToken, home.id),
          () => api.advanceEpoch(peer.accessToken, home.id, 2),
          () => api.removeMember(peer.accessToken, home.id, owner.user.id),
          () => api.uploadEnvelopes(peer.accessToken, home.id, [selfEnvelope]),
        ]) {
          var forbidden = false;
          try {
            await action();
          } on RelayFailure catch (error) {
            forbidden = error.kind == RelayFailureKind.forbidden;
          }
          require(forbidden);
        }
        checks['adultFiveOwnerActionsDenied'] = true;
        final directory = await api.members(peer.accessToken, home.id);
        final signing = {
          for (final member in directory)
            for (final device in member.devices)
              device.id: device.signingPublicKey,
        };
        Future<BudgetState> download(String token, HouseholdKey key) async {
          var cursor = 0;
          var state = BudgetState.fold([]);
          while (true) {
            final page = await api.pull(
              token,
              home.id,
              after: cursor,
              limit: 2,
            );
            for (final row in page.ops) {
              final publicKey = signing[row.authorDeviceId];
              require(publicKey != null);
              state = state.apply(
                await openSealedOp(
                  sealed: row.sealed,
                  householdId: home.id,
                  keyring: {1: key},
                  authorSigningPublicKey: publicKey!,
                  authorDeviceId: row.authorDeviceId,
                  verify: crypto.verify,
                ),
              );
            }
            cursor = page.lastSeq;
            if (!page.hasMore) return state;
          }
        }

        reach('full-history-to-new-member');
        final peerInitial = await download(peer.accessToken, peerHdk);
        require(
          canonicalJson(peerInitial.toJson()) ==
              canonicalJson(ownerInitial.toJson()),
        );
        checks['newMemberFullEncryptedHistory'] = true;
        reach('independent-offline-edits');
        final expenseA = operation(
          owner,
          EntityKind.transaction,
          newEntityId(),
          {
            'kind': 'expense',
            'amount': const Money(1234).toJson(),
            'accountId': accountId,
            'categoryId': categoryId,
            'date': '2026-12-01',
          },
        );
        final expenseB = operation(
          peer,
          EntityKind.transaction,
          newEntityId(),
          {
            'kind': 'expense',
            'amount': const Money(500).toJson(),
            'accountId': accountId,
            'categoryId': categoryId,
            'date': '2026-12-01',
          },
        );
        final localA = ownerInitial.apply(expenseA),
            localB = peerInitial.apply(expenseB);
        require(
          localA.view.transactions.length == 1 &&
              localB.view.transactions.length == 1,
        );
        final sealedA = await sealOp(
          op: expenseA,
          householdId: home.id,
          hdk: hdk,
          signingKeyHandle: 'owner',
          sign: crypto.sign,
        );
        final sealedB = await sealOp(
          op: expenseB,
          householdId: home.id,
          hdk: peerHdk,
          signingKeyHandle: 'peer',
          sign: crypto.sign,
        );
        await api.push(peer.accessToken, home.id, [sealedB]);
        await api.push(owner.accessToken, home.id, [sealedA]);
        reach('two-writer-convergence');
        final finalA = await download(owner.accessToken, hdk);
        final finalB = await download(peer.accessToken, peerHdk);
        require(
          canonicalJson(finalA.toJson()) == canonicalJson(finalB.toJson()),
        );
        require(finalA.view.invalid.isEmpty && finalB.view.invalid.isEmpty);
        require(
          monthSummary(finalA.view, '2026-12').totals.spent.minor == 1734,
        );
        require(accountBalance(finalA.view, accountId).minor == 8266);
        checks['twoWriterEncryptedConvergence'] = true;
        reach('member-revocation-and-rekey');
        await api.removeMember(owner.accessToken, home.id, peer.user.id);
        for (final action in <Future<Object?> Function()>[
          () => api.pull(peer.accessToken, home.id, after: 0),
          () => api.envelopes(peer.accessToken, home.id),
        ]) {
          var denied = false;
          try {
            await action();
          } on RelayFailure catch (error) {
            denied = error.kind == RelayFailureKind.notFound;
          }
          require(denied);
        }
        final newHdk = await generateHdk(2);
        final newEnvelope = await wrapHdkForDevice(
          hdk: newHdk,
          householdId: home.id,
          recipientDeviceId: owner.deviceId,
          senderAgreementKeyHandle: 'owner',
          recipientAgreementPublicKey: ownerDevice.agreementPublicKey,
          agree: crypto.agree,
        );
        await api.uploadEnvelopes(owner.accessToken, home.id, [newEnvelope]);
        require(
          (await api.advanceEpoch(
                owner.accessToken,
                home.id,
                2,
              )).currentKeyEpoch ==
              2,
        );
        var staleDenied = false;
        final staleOperation = operation(
          owner,
          EntityKind.transaction,
          newEntityId(),
          {
            'kind': 'expense',
            'amount': const Money(100).toJson(),
            'accountId': accountId,
            'categoryId': categoryId,
            'date': '2026-12-01',
          },
        );
        final staleSeal = await sealOp(
          op: staleOperation,
          householdId: home.id,
          hdk: hdk,
          signingKeyHandle: 'owner',
          sign: crypto.sign,
        );
        try {
          await api.push(owner.accessToken, home.id, [staleSeal]);
        } on RelayFailure catch (error) {
          staleDenied = error.kind == RelayFailureKind.conflict;
        }
        require(staleDenied);
        final currentSeal = await sealOp(
          op: staleOperation,
          householdId: home.id,
          hdk: newHdk,
          signingKeyHandle: 'owner',
          sign: crypto.sign,
        );
        await api.push(owner.accessToken, home.id, [currentSeal]);
        var oldKeyDenied = false;
        try {
          await openSealedOp(
            sealed: currentSeal,
            householdId: home.id,
            keyring: {1: peerHdk},
            authorSigningPublicKey: ownerDevice.signingPublicKey,
            authorDeviceId: owner.deviceId,
            verify: crypto.verify,
          );
        } on CryptoError {
          oldKeyDenied = true;
        }
        require(oldKeyDenied);
        var peerUnwrapDenied = false;
        try {
          await unwrapHdk(
            envelope: newEnvelope,
            householdId: home.id,
            recipientAgreementKeyHandle: 'peer',
            senderAgreementPublicKey: ownerDevice.agreementPublicKey,
            agree: crypto.agree,
          );
        } on CryptoError {
          peerUnwrapDenied = true;
        }
        require(peerUnwrapDenied);
        checks['memberRevocationAndEpochRotation'] = true;
        checks['revokedMemberCannotReceiveOrDecryptNewEpoch'] = true;

        reach('refresh-replay-family-revocation');
        final rotated = await auth.refresh(peer.refreshToken);
        require(rotated.refreshToken != peer.refreshToken);
        var expired = false;
        try {
          await auth.refresh(peer.refreshToken);
        } on AuthFailure catch (error) {
          expired = error.kind == AuthFailureKind.expired;
        }
        require(expired);
        final me = await client
            .get(
              api.baseUri.replace(path: '${api.baseUri.path}/me'),
              headers: {'authorization': 'Bearer ${rotated.accessToken}'},
            )
            .timeout(const Duration(seconds: 10));
        require(me.statusCode == 401);
        checks['refreshReplayRevokesFamily'] = true;
        reach('owner-signout');
        await auth.signOut(owner.accessToken);
        final signedOut = await client
            .get(
              api.baseUri.replace(path: '${api.baseUri.path}/me'),
              headers: {'authorization': 'Bearer ${owner.accessToken}'},
            )
            .timeout(const Duration(seconds: 10));
        require(signedOut.statusCode == 401);
        checks['signoutRevokesSession'] = true;
        if (databaseContainer.isNotEmpty || apiContainer.isNotEmpty) {
          reach('server-zero-knowledge-scan');
          require(
            databaseContainer.startsWith('symply-flutter-gate-') &&
                apiContainer.startsWith('symply-flutter-gate-'),
          );
          final keyBytes = await exportHdkRaw(hdk);
          final newKeyBytes = await exportHdkRaw(newHdk);
          try {
            final needles = <String>[
              'Synthetic relay budget',
              'Synthetic cash',
              'Synthetic groceries',
              '"openingBalance":',
              '"amount":',
              'Gate-Only88!$runId-7nLpQ',
              invite.secret!,
              invite.code!,
              owner.accessToken,
              owner.refreshToken,
              peer.accessToken,
              peer.refreshToken,
              rotated.accessToken,
              rotated.refreshToken,
              toBase64Url(keyBytes),
              base64.encode(keyBytes),
              toBase64Url(newKeyBytes),
              base64.encode(newKeyBytes),
            ];
            final dump = await Process.run('docker', [
              'exec',
              databaseContainer,
              'sh',
              '-c',
              'pg_dump -U "\$POSTGRES_USER" "\$POSTGRES_DB"',
            ]).timeout(const Duration(seconds: 20));
            require(dump.exitCode == 0);
            final database = dump.stdout as String;
            require(needles.every((needle) => !database.contains(needle)));
            checks['databaseContainsNoFixturePlaintextOrSecrets'] = true;
            final logs = await Process.run('docker', [
              'logs',
              apiContainer,
            ]).timeout(const Duration(seconds: 20));
            require(logs.exitCode == 0);
            final text = '${logs.stdout}${logs.stderr}';
            require(needles.every((needle) => !text.contains(needle)));
            checks['apiLogsContainNoFixturePlaintextOrSecrets'] = true;
            // Neither dump nor logs are retained. Only sanitized verdicts persist.
          } finally {
            keyBytes.fillRange(0, keyBytes.length, 0);
            newKeyBytes.fillRange(0, newKeyBytes.length, 0);
          }
        }
        reach('assertions-complete');
        report('PASS');
      } catch (_) {
        report('FAIL');
        fail('Live isolated relay gate failed at $stage.');
      }
    },
    skip: endpoint.isEmpty || runId.isEmpty,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
