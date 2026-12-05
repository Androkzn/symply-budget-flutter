// AC-HH-02 authorization matrix (SB-HH-1, SB-HH-4).
//
// Two parts:
//  1. Always runs: every operation in specification/openapi.yaml must have a
//     row in [matrix], and each row's role rule must be the one the contract
//     text states. A new or changed operation fails here, so the stand matrix
//     cannot silently miss one.
//  2. Opt-in, REAL isolated Spring stand (never the Ionic stand on 8090):
//       SYMPLY_GATE_API_BASE=http://127.0.0.1:18080/v1 \
//       SYMPLY_GATE_RUN_ID=<fresh-id> \
//       SYMPLY_GATE_EVIDENCE_DIR=<dir> \
//       flutter test --no-pub test/integration/household_authz_matrix_test.dart
//     (each value may also be passed as --dart-define). Synthetic accounts,
//     P-256 device keys from the Node/OpenSSL reference provider, real HDK
//     wraps and sealed ops from lib/sync/crypto.dart. Setup goes through
//     SpringAuthApi/RelayApi; matrix cells are raw probes because RelayApi
//     keeps only a failure kind and cannot send an unauthenticated request.
//
// Expected statuses come from the contract only:
//  - owner: the operation's 2xx response;
//  - adult: 403 where the description says "OWNER only"; the 2xx otherwise;
//    removeMember "(or self, to leave)" and uploadKeyEnvelopes "Only OWNER may
//    address other members' devices" get one cell per branch;
//  - non-member (owner of another household): 404, per getHousehold "404 when
//    the caller is not an active member" (every household operation lists 404;
//    SPRING_TRD TR-SEC-4 "Unknown or foreign households return 404");
//  - unauthenticated: 401 (global `security: bearer`).
// An operation that lists 403 without stating who may call it is a contract
// gap: its adult cell is observed and recorded, never asserted.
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

String _setting(String name, String defined) {
  final value = Platform.environment[name];
  return value != null && value.isNotEmpty ? value : defined;
}

final _endpoint = _setting(
  'SYMPLY_GATE_API_BASE',
  const String.fromEnvironment('SYMPLY_GATE_API_BASE'),
);
final _runIdSetting = _setting(
  'SYMPLY_GATE_RUN_ID',
  const String.fromEnvironment('SYMPLY_GATE_RUN_ID'),
);
final _evidenceDir = _setting(
  'SYMPLY_GATE_EVIDENCE_DIR',
  const String.fromEnvironment('SYMPLY_GATE_EVIDENCE_DIR'),
);

/// Role rule as the contract states it.
enum Rule {
  /// `security: []`.
  public,

  /// Protected, not scoped to a household path.
  account,

  /// Any active member (no role text, no 403 listed).
  member,

  /// "OWNER only".
  ownerOnly,

  /// "OWNER only (or self, to leave)".
  ownerOrSelf,

  /// "Only OWNER may address other members' devices".
  ownerForOthersDevices,

  /// Lists 403 but states no role rule: contract gap.
  unstated,
}

class Row {
  const Row(this.method, this.path, this.rule);
  final String method, path;
  final Rule rule;
}

/// One row per openapi operation. Checked against the contract text below.
const matrix = <String, Row>{
  'register': Row('POST', '/auth/register', Rule.public),
  'login': Row('POST', '/auth/login', Rule.public),
  'refresh': Row('POST', '/auth/refresh', Rule.public),
  'logout': Row('POST', '/auth/logout', Rule.account),
  'me': Row('GET', '/me', Rule.account),
  'deleteAccount': Row('DELETE', '/me', Rule.account),
  'listDevices': Row('GET', '/devices', Rule.account),
  'revokeDevice': Row('POST', '/devices/{deviceId}/revoke', Rule.account),
  'listHouseholds': Row('GET', '/households', Rule.account),
  'createHousehold': Row('POST', '/households', Rule.account),
  'getHousehold': Row('GET', '/households/{householdId}', Rule.member),
  'advanceKeyEpoch': Row('PATCH', '/households/{householdId}', Rule.ownerOnly),
  'listMembers': Row('GET', '/households/{householdId}/members', Rule.member),
  'removeMember': Row(
    'DELETE',
    '/households/{householdId}/members/{userId}',
    Rule.ownerOrSelf,
  ),
  'listInvites': Row(
    'GET',
    '/households/{householdId}/invites',
    Rule.ownerOnly,
  ),
  'createInvite': Row(
    'POST',
    '/households/{householdId}/invites',
    Rule.ownerOnly,
  ),
  'revokeInvite': Row(
    'DELETE',
    '/households/{householdId}/invites/{inviteId}',
    Rule.unstated,
  ),
  'acceptInvite': Row('POST', '/invites/accept', Rule.account),
  'listJoinRequests': Row(
    'GET',
    '/households/{householdId}/join-requests',
    Rule.ownerOnly,
  ),
  'approveJoinRequest': Row(
    'POST',
    '/households/{householdId}/join-requests/{requestId}/approve',
    Rule.ownerOnly,
  ),
  'rejectJoinRequest': Row(
    'POST',
    '/households/{householdId}/join-requests/{requestId}/reject',
    Rule.unstated,
  ),
  'listMyKeyEnvelopes': Row(
    'GET',
    '/households/{householdId}/key-envelopes',
    Rule.member,
  ),
  'uploadKeyEnvelopes': Row(
    'POST',
    '/households/{householdId}/key-envelopes',
    Rule.ownerForOthersDevices,
  ),
  'pullOps': Row('GET', '/households/{householdId}/ops', Rule.member),
  'pushOps': Row('POST', '/households/{householdId}/ops', Rule.member),
};

class ContractOp {
  ContractOp(this.method, this.path);
  final String method, path;
  String operationId = '';
  bool public = false;
  final text = StringBuffer();
  final responses = <int>[];
  bool get householdScoped => path.contains('{householdId}');
  int get success => responses.firstWhere((c) => c >= 200 && c < 300);

  Rule get derivedRule {
    final words = text.toString();
    if (public) return Rule.public;
    if (words.contains('OWNER only (or self')) return Rule.ownerOrSelf;
    if (words.contains('OWNER only')) return Rule.ownerOnly;
    if (words.contains('Only OWNER may address')) {
      return Rule.ownerForOthersDevices;
    }
    if (!householdScoped) return Rule.account;
    return responses.contains(403) ? Rule.unstated : Rule.member;
  }
}

/// Minimal line parser for the pinned contract's `paths:` block.
List<ContractOp> parseContract(String yaml) {
  final ops = <ContractOp>[];
  String? path;
  ContractOp? current;
  var inPaths = false;
  final pathLine = RegExp(r'^  (/\S*):\s*$');
  final methodLine = RegExp(r'^    (get|put|post|patch|delete):\s*$');
  final responseLine = RegExp(r"^        '(\d{3})':");
  for (final line in const LineSplitter().convert(yaml)) {
    if (line == 'paths:') {
      inPaths = true;
      continue;
    }
    if (!inPaths) continue;
    if (line.isNotEmpty && !line.startsWith(' ')) break;
    final p = pathLine.firstMatch(line);
    if (p != null) {
      path = p.group(1);
      current = null;
      continue;
    }
    final m = methodLine.firstMatch(line);
    if (m != null && path != null) {
      current = ContractOp(m.group(1)!.toUpperCase(), path);
      ops.add(current);
      continue;
    }
    if (current == null) continue;
    final trimmed = line.trim();
    if (trimmed.startsWith('operationId:')) {
      current.operationId = trimmed.substring('operationId:'.length).trim();
    } else if (trimmed == 'security: []') {
      current.public = true;
    }
    final r = responseLine.firstMatch(line);
    if (r != null) current.responses.add(int.parse(r.group(1)!));
    current.text.writeln(trimmed);
  }
  return ops;
}

List<ContractOp> loadContract() =>
    parseContract(File('specification/openapi.yaml').readAsStringSync());

// ---------------------------------------------------------------------------
// Stand fixtures.

class RealCrypto {
  RealCrypto._(this.process) {
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          final row = jsonDecode(line) as Map;
          final pending = _pending.remove(row['id']);
          if (row['ok'] == true) {
            pending?.complete(row['value']);
          } else {
            pending?.completeError(StateError('Reference crypto failed.'));
          }
        });
    process.stderr.drain<void>();
  }
  final Process process;
  final _pending = <int, Completer<Object?>>{};
  int _id = 0;
  static Future<RealCrypto> start() async =>
      RealCrypto._(await Process.start('node', ['test/sync/node_crypto.cjs']));
  Future<Object?> request(String method, Map<String, Object?> fields) {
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
  Future<void> close() async {
    await process.stdin.close();
    try {
      await process.exitCode.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      process.kill();
    }
  }
}

class Actor {
  Actor(this.handle, this.session, this.agreementKey);
  final String handle, agreementKey;
  final Session session;
  String get token => session.accessToken;
  String get userId => session.user.id;
  String get deviceId => session.deviceId;
}

class Probe {
  Probe(this.status, this.code);
  final int status;
  final String? code;
}

class Cell {
  Cell({
    required this.operationId,
    required this.actor,
    required this.expected,
    required this.observed,
    required this.code,
    required this.basis,
  });
  final String operationId, actor, basis;
  final int? expected;
  final int observed;
  final String? code;
  String get verdict => expected == null
      ? 'observed'
      : expected == observed
      ? 'pass'
      : 'fail';
  Map<String, Object?> toJson() => {
    'operationId': operationId,
    'method': matrix[operationId]!.method,
    'path': matrix[operationId]!.path,
    'actor': actor,
    'expected': expected,
    'observed': observed,
    'problemCode': code,
    'verdict': verdict,
    'basis': basis,
  };
}

Future<String> _git(List<String> args) async {
  final result = await Process.run('git', args);
  return (result.stdout as String).trim();
}

void main() {
  test('every openapi operation has a matrix row with the contract rule', () {
    final contract = loadContract();
    expect(contract, isNotEmpty);
    final ids = {for (final op in contract) op.operationId};
    expect(ids, hasLength(contract.length), reason: 'duplicate operationId');
    expect(
      ids.difference(matrix.keys.toSet()),
      isEmpty,
      reason: 'operations missing from the authorization matrix',
    );
    expect(
      matrix.keys.toSet().difference(ids),
      isEmpty,
      reason: 'matrix rows with no openapi operation',
    );
    for (final op in contract) {
      final row = matrix[op.operationId]!;
      expect('${row.method} ${row.path}', '${op.method} ${op.path}');
      expect(row.rule, op.derivedRule, reason: op.operationId);
      op.success; // throws when an operation has no 2xx response
    }
    // The household-scoped set the stand run must exercise in every role.
    expect(contract.where((op) => op.householdScoped).length, 14);
  });

  final enabled = _endpoint.isNotEmpty;
  test(
    'AC-HH-02 stand matrix: owner, adult, non-member and anonymous',
    () async {
      final uri = Uri.parse(_endpoint);
      if (!const {'127.0.0.1', 'localhost', '::1'}.contains(uri.host) ||
          uri.port == 8090) {
        fail('Refusing a non-isolated stand: only loopback, never port 8090.');
      }
      final runId = _runIdSetting.isNotEmpty
          ? _runIdSetting
          : 'hz${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
      expect(RegExp(r'^[a-z0-9-]{6,32}$').hasMatch(runId), isTrue);
      final contract = {for (final op in loadContract()) op.operationId: op};
      final client = http.Client();
      addTearDown(client.close);
      final auth = SpringAuthApi(baseUri: uri, client: client);
      final api = RelayApi(baseUri: uri, client: client);
      final crypto = await RealCrypto.start();
      addTearDown(crypto.close);
      final cells = <Cell>[];
      final throttleWaits = <String>[];
      final started = DateTime.now().toUtc();
      String stage = 'enroll';

      Future<Probe> probe(
        String method,
        String path, {
        String? token,
        Object? body,
        Map<String, String>? query,
      }) async {
        final target = uri.replace(
          path: '${uri.path}$path',
          queryParameters: query,
        );
        final request = http.Request(method, target)..followRedirects = false;
        request.headers['accept'] =
            'application/json, application/problem+json';
        if (token != null) request.headers['authorization'] = 'Bearer $token';
        if (body != null) {
          request.headers['content-type'] = 'application/json';
          request.body = jsonEncode(body);
        }
        final response = await http.Response.fromStream(
          await client.send(request),
        ).timeout(const Duration(seconds: 15));
        String? code;
        // Only problem bodies: a 201 invite's `code` is a one-time secret.
        if (response.statusCode >= 400) {
          try {
            final json = jsonDecode(response.body);
            if (json is Map && json['code'] is String) code = json['code'];
          } catch (_) {}
        }
        return Probe(response.statusCode, code);
      }

      String fill(String path, Map<String, String> ids) =>
          path.replaceAllMapped(
            RegExp(r'\{(\w+)\}'),
            (m) => ids[m.group(1)!] ?? (throw StateError('no ${m.group(1)}')),
          );

      Future<void> cell(
        String operationId,
        String actorLabel,
        Actor? actor,
        int? expected,
        String basis, {
        required Map<String, String> ids,
        Object? body,
        Map<String, String>? query,
        String? token,
      }) async {
        final row = matrix[operationId]!;
        final result = await probe(
          row.method,
          fill(row.path, ids),
          token: token ?? actor?.token,
          body: body,
          query: query,
        );
        cells.add(
          Cell(
            operationId: operationId,
            actor: actorLabel,
            expected: expected,
            observed: result.status,
            code: result.code,
            basis: basis,
          ),
        );
      }

      int ok(String operationId) => contract[operationId]!.success;

      // The stand rate-limits register (3/min) and login (5/min) per client
      // IP and invite accept (10/h) per IP and user. Setup waits out a 429
      // instead of failing; matrix cells never retry.
      Future<T> patiently<T>(String what, Future<T> Function() action) async {
        for (var attempt = 1; ; attempt++) {
          try {
            return await action();
          } catch (error) {
            final throttled = switch (error) {
              RegistrationFailure(:final kind) =>
                kind == RegistrationFailureKind.throttled,
              AuthFailure(:final kind) => kind == AuthFailureKind.throttled,
              RelayFailure(:final kind) => kind == RelayFailureKind.throttled,
              _ => false,
            };
            if (!throttled || attempt >= 12) rethrow;
            throttleWaits.add(what);
            await Future<void>.delayed(
              Duration(seconds: what == 'accept' ? 60 : 21),
            );
          }
        }
      }

      Future<Actor> enroll(String handle, {String? asUser}) async {
        final keys = Map<String, Object?>.from(
          await crypto.request('create', {'account': handle}) as Map,
        );
        final user = asUser ?? handle;
        final email = 'authz-$runId-$user@example.test';
        final password = 'Gate-Only88!$runId-7nLpQ';
        if (asUser == null) {
          await patiently(
            'register',
            () => auth.register(
              email: email,
              password: password,
              displayName: 'Authz $user',
            ),
          );
        }
        final session = await patiently(
          'login',
          () => auth.signIn(
            email: email,
            password: password,
            device: DeviceRegistration(
              name: 'Synthetic authz $handle',
              agreementPublicKey: keys['agreement'] as String,
              signingPublicKey: keys['signing'] as String,
            ),
          ),
        );
        return Actor(handle, session, keys['agreement'] as String);
      }

      Future<KeyEnvelopeUpload> wrap(
        HouseholdKey hdk,
        String householdId,
        Actor sender,
        String recipientDeviceId,
        String recipientAgreementKey,
      ) => wrapHdkForDevice(
        hdk: hdk,
        householdId: householdId,
        recipientDeviceId: recipientDeviceId,
        senderAgreementKeyHandle: sender.handle,
        recipientAgreementPublicKey: recipientAgreementKey,
        agree: crypto.agree,
      );

      Future<SealedOpUpload> sealed(
        Actor author,
        String householdId,
        HouseholdKey hdk,
      ) => sealOp(
        op: BudgetOp(
          opId: newEntityId(),
          hlc: HlcClock(author.deviceId)
              .send(DateTime.now().millisecondsSinceEpoch)
              .stamp,
          deviceId: author.deviceId,
          memberId: author.userId,
          entity: EntityKind.categoryGroup,
          entityId: newEntityId(),
          action: OpAction.upsert,
          fields: {'name': 'Synthetic authz', 'order': 0},
        ),
        householdId: householdId,
        hdk: hdk,
        signingKeyHandle: author.handle,
        sign: crypto.sign,
      );

      Future<void> writeEvidence(String verdict, [Object? error]) async {
        if (_evidenceDir.isEmpty) return;
        final dir = Directory(_evidenceDir)..createSync(recursive: true);
        final household = contract.values
            .where((op) => op.householdScoped)
            .map((op) => op.operationId)
            .toList();
        final coverage = <String, Map<String, List<String>>>{};
        for (final c in cells) {
          coverage
              .putIfAbsent(c.operationId, () => {})
              .putIfAbsent(c.actor.split(':').first, () => [])
              .add('${c.expected ?? '?'}/${c.observed}');
        }
        final summary = {
          'runId': runId,
          'case': 'AC-HH-02',
          'requirements': ['SB-HH-1', 'SB-HH-4'],
          'git': await _git(['rev-parse', 'HEAD']),
          'gitDirty': (await _git(['status', '--porcelain'])).isNotEmpty,
          'api': _endpoint,
          'contract': 'specification/openapi.yaml',
          'startedAt': started.toIso8601String(),
          'finishedAt': DateTime.now().toUtc().toIso8601String(),
          'stage': stage,
          'verdict': verdict,
          'error': ?error?.toString(),
          'householdScopedOperations': household,
          'counts': {
            'cells': cells.length,
            'pass': cells.where((c) => c.verdict == 'pass').length,
            'fail': cells.where((c) => c.verdict == 'fail').length,
            'observed': cells.where((c) => c.verdict == 'observed').length,
          },
          'throttleWaits': throttleWaits,
          'coverage': coverage,
          'results': [for (final c in cells) c.toJson()],
        };
        File('${dir.path}/summary.json').writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert(summary),
        );
      }

      try {
        // ---------------------------------------------------------------
        // Setup through the app's own auth/relay clients.
        // Three invite accepts per run (adult, joiner, decliner): the stand
        // allows ten per hour per client IP.
        final owner = await enroll('owner'); // H1 OWNER
        final adult = await enroll('adult'); // H1 ADULT
        final adultSecond = await enroll('adultb', asUser: 'adult');
        final outsider = await enroll('outsider'); // H2 OWNER, not in H1
        // Pending, denied for others, then approved by the owner; becomes the
        // second ADULT that the owner removes.
        final joiner = await enroll('joiner');
        // Pending, observed for the adult, then rejected by the owner.
        final decliner = await enroll('decliner');
        stage = 'households';
        final h1 = (await api.createHousehold(owner.token)).id;
        final h2 = (await api.createHousehold(outsider.token)).id;
        expect(h1 == h2, isFalse);
        final hdk = await generateHdk(1);
        await api.uploadEnvelopes(owner.token, h1, [
          await wrap(hdk, h1, owner, owner.deviceId, owner.agreementKey),
        ]);
        Future<RelayJoinRequest> request(Actor who) async {
          final invite = await api.createInvite(owner.token, h1);
          return patiently(
            'accept',
            () => api.acceptInvite(
              who.token,
              code: invite.code,
              expectedHouseholdId: h1,
            ),
          );
        }

        final adultJoin = await request(adult);
        await api.approve(owner.token, h1, adultJoin.id, [
          await wrap(hdk, h1, owner, adult.deviceId, adult.agreementKey),
        ]);
        final roles = {
          for (final m in await api.members(owner.token, h1)) m.userId: m.role,
        };
        expect(roles, {owner.userId: 'OWNER', adult.userId: 'ADULT'});
        expect((await api.household(adult.token, h1)).role, 'ADULT');
        expect((await api.household(outsider.token, h2)).role, 'OWNER');
        final joinA = await request(joiner);
        final joinC = await request(decliner);
        final ownerRevokes = await api.createInvite(owner.token, h1);
        final adultRevokes = await api.createInvite(owner.token, h1);

        const forged = 'forged.invalid.token';
        final base = {'householdId': h1};
        const member = 'openapi: any active member (no role rule)';
        const ownerOnly = 'openapi: "OWNER only" -> 403';
        const foreign =
            'openapi getHousehold "404 when the caller is not an active '
            'member"; TRD TR-SEC-4';
        const anon = 'openapi security: bearer (global) -> 401';
        const gap = 'GAP: openapi lists 403 but states no role rule';

        // Every household-scoped call for the non-member and anonymous
        // columns uses H1 ids and otherwise valid bodies, so the denial is
        // about who calls, not what is sent.
        Future<void> outsiderAndAnon(
          String op, {
          Map<String, String>? ids,
          Object? body,
          Map<String, String>? query,
        }) async {
          await cell(
            op,
            'non-member(H2 owner)',
            outsider,
            404,
            foreign,
            ids: ids ?? base,
            body: body,
            query: query,
          );
          await cell(
            op,
            'anonymous:no-header',
            null,
            401,
            anon,
            ids: ids ?? base,
            body: body,
            query: query,
          );
          await cell(
            op,
            'anonymous:forged-token',
            null,
            401,
            anon,
            ids: ids ?? base,
            body: body,
            query: query,
            token: forged,
          );
        }

        // ---------------------------------------------------------------
        stage = 'read-only';
        for (final op in [
          'getHousehold',
          'listMembers',
          'listMyKeyEnvelopes',
        ]) {
          await cell(op, 'owner', owner, ok(op), member, ids: base);
          await cell(op, 'adult', adult, ok(op), member, ids: base);
          await outsiderAndAnon(op);
        }
        const pull = {'after': '0', 'limit': '500'};
        await cell(
          'pullOps',
          'owner',
          owner,
          ok('pullOps'),
          member,
          ids: base,
          query: pull,
        );
        await cell(
          'pullOps',
          'adult',
          adult,
          ok('pullOps'),
          member,
          ids: base,
          query: pull,
        );
        await outsiderAndAnon('pullOps', query: pull);
        for (final op in ['listInvites', 'listJoinRequests']) {
          await cell(op, 'owner', owner, ok(op), ownerOnly, ids: base);
          await cell(op, 'adult', adult, 403, ownerOnly, ids: base);
          await outsiderAndAnon(op);
        }

        stage = 'create-invite';
        await cell(
          'createInvite',
          'owner',
          owner,
          ok('createInvite'),
          ownerOnly,
          ids: base,
        );
        await cell('createInvite', 'adult', adult, 403, ownerOnly, ids: base);
        await outsiderAndAnon('createInvite');

        stage = 'push-ops';
        Future<Map<String, Object?>> opsBody(Actor author) async => {
          'ops': [(await sealed(author, h1, hdk)).toJson()],
        };
        await cell(
          'pushOps',
          'owner',
          owner,
          ok('pushOps'),
          member,
          ids: base,
          body: await opsBody(owner),
        );
        await cell(
          'pushOps',
          'adult',
          adult,
          ok('pushOps'),
          member,
          ids: base,
          body: await opsBody(adult),
        );
        await outsiderAndAnon('pushOps', body: await opsBody(outsider));

        stage = 'upload-envelopes';
        Map<String, Object?> envelopes(List<KeyEnvelopeUpload> list) => {
          'envelopes': [for (final e in list) e.toJson()],
        };
        const uploadRule =
            'openapi: "Any active member device may upload envelopes for its '
            'own other devices. Only OWNER may address other members\' '
            'devices."';
        await cell(
          'uploadKeyEnvelopes',
          'owner:other-member-device',
          owner,
          ok('uploadKeyEnvelopes'),
          uploadRule,
          ids: base,
          body: envelopes([
            await wrap(
              hdk,
              h1,
              owner,
              adultSecond.deviceId,
              adultSecond.agreementKey,
            ),
          ]),
        );
        await cell(
          'uploadKeyEnvelopes',
          'adult:own-other-device',
          adult,
          ok('uploadKeyEnvelopes'),
          uploadRule,
          ids: base,
          body: envelopes([
            await wrap(
              hdk,
              h1,
              adult,
              adultSecond.deviceId,
              adultSecond.agreementKey,
            ),
          ]),
        );
        await cell(
          'uploadKeyEnvelopes',
          'adult:other-member-device',
          adult,
          403,
          uploadRule,
          ids: base,
          body: envelopes([
            await wrap(hdk, h1, adult, owner.deviceId, owner.agreementKey),
          ]),
        );
        await outsiderAndAnon(
          'uploadKeyEnvelopes',
          body: envelopes([
            await wrap(hdk, h1, outsider, owner.deviceId, owner.agreementKey),
          ]),
        );

        stage = 'join-requests';
        Future<Map<String, Object?>> approveBody(RelayJoinRequest join) async =>
            envelopes([
              await wrap(
                hdk,
                h1,
                owner,
                join.device.id,
                join.device.agreementPublicKey,
              ),
            ]);
        final idsA = {...base, 'requestId': joinA.id};
        await outsiderAndAnon(
          'approveJoinRequest',
          ids: idsA,
          body: await approveBody(joinA),
        );
        await cell(
          'approveJoinRequest',
          'adult',
          adult,
          403,
          ownerOnly,
          ids: idsA,
          body: await approveBody(joinA),
        );
        await cell(
          'approveJoinRequest',
          'owner',
          owner,
          ok('approveJoinRequest'),
          ownerOnly,
          ids: idsA,
          body: await approveBody(joinA),
        );
        final idsC = {...base, 'requestId': joinC.id};
        await outsiderAndAnon('rejectJoinRequest', ids: idsC);
        await cell('rejectJoinRequest', 'adult', adult, null, gap, ids: idsC);
        var ownerRejects = idsC;
        if (cells.last.observed < 300) {
          // The adult consumed the request: the owner needs a fresh one.
          final again = await enroll('decliner2');
          ownerRejects = {...base, 'requestId': (await request(again)).id};
        }
        await cell(
          'rejectJoinRequest',
          'owner',
          owner,
          ok('rejectJoinRequest'),
          gap,
          ids: ownerRejects,
        );

        stage = 'revoke-invite';
        final inviteIds = {...base, 'inviteId': adultRevokes.id};
        await outsiderAndAnon('revokeInvite', ids: inviteIds);
        await cell(
          'revokeInvite',
          'owner',
          owner,
          ok('revokeInvite'),
          gap,
          ids: {...base, 'inviteId': ownerRevokes.id},
        );
        await cell('revokeInvite', 'adult', adult, null, gap, ids: inviteIds);

        stage = 'remove-member';
        const removeRule = 'openapi: "OWNER only (or self, to leave)"';
        await outsiderAndAnon(
          'removeMember',
          ids: {...base, 'userId': adult.userId},
        );
        await cell(
          'removeMember',
          'non-member(H2 owner):self-leave',
          outsider,
          404,
          foreign,
          ids: {...base, 'userId': outsider.userId},
        );
        await cell(
          'removeMember',
          'adult:remove-owner',
          adult,
          403,
          removeRule,
          ids: {...base, 'userId': owner.userId},
        );
        await cell(
          'removeMember',
          'adult:remove-other-adult',
          adult,
          403,
          removeRule,
          ids: {...base, 'userId': joiner.userId},
        );
        await cell(
          'removeMember',
          'owner:remove-adult',
          owner,
          ok('removeMember'),
          removeRule,
          ids: {...base, 'userId': joiner.userId},
        );

        stage = 'advance-epoch';
        const epochBody = {'currentKeyEpoch': 2};
        await outsiderAndAnon('advanceKeyEpoch', body: epochBody);
        await cell(
          'advanceKeyEpoch',
          'adult',
          adult,
          403,
          ownerOnly,
          ids: base,
          body: epochBody,
        );
        final next = await generateHdk(2);
        final active = [
          for (final m in await api.members(owner.token, h1))
            for (final d in m.devices)
              await wrap(next, h1, owner, d.id, d.agreementPublicKey),
        ];
        await api.uploadEnvelopes(owner.token, h1, active);
        await cell(
          'advanceKeyEpoch',
          'owner',
          owner,
          ok('advanceKeyEpoch'),
          ownerOnly,
          ids: base,
          body: epochBody,
        );

        stage = 'leave';
        await cell(
          'removeMember',
          'adult:self-leave',
          adult,
          ok('removeMember'),
          removeRule,
          ids: {...base, 'userId': adult.userId},
        );

        await cell(
          'getHousehold',
          'non-member(former adult)',
          adult,
          404,
          foreign,
          ids: base,
        );

        stage = 'account-scoped';
        // Every remaining protected operation denies the anonymous caller.
        final accountIds = {'deviceId': owner.deviceId};
        final bodies = <String, Object?>{
          'acceptInvite': {'code': 'ABCDEFGH'},
        };
        for (final op in contract.values.where(
          (op) => op.derivedRule == Rule.account,
        )) {
          for (final (label, token) in [
            ('anonymous:no-header', null),
            ('anonymous:forged-token', forged),
          ]) {
            await cell(
              op.operationId,
              label,
              null,
              401,
              anon,
              ids: accountIds,
              body: bodies[op.operationId],
              token: token,
            );
          }
        }
        // revokeDevice has no household; another user's device is the
        // cross-account case. 404 is its only documented non-auth denial.
        const revokeRule =
            'openapi revokeDevice: responses 204/401/404 only; GAP: no '
            'ownership rule stated';
        await cell(
          'revokeDevice',
          'non-member(H2 owner):others-device',
          outsider,
          404,
          revokeRule,
          ids: accountIds,
        );
        await cell(
          'revokeDevice',
          'former-adult:owner-device',
          adult,
          404,
          revokeRule,
          ids: accountIds,
        );

        stage = 'complete';
        final household = contract.values.where((op) => op.householdScoped);
        for (final op in household) {
          final actors = cells
              .where((c) => c.operationId == op.operationId)
              .map((c) => c.actor.split(':').first)
              .toSet();
          expect(
            actors,
            containsAll([
              'owner',
              'adult',
              'non-member(H2 owner)',
              'anonymous',
            ]),
            reason: '${op.operationId} lacks a role column',
          );
        }
        for (final op in contract.values.where((op) => !op.public)) {
          expect(
            cells.any(
              (c) =>
                  c.operationId == op.operationId &&
                  c.actor.startsWith('anonymous'),
            ),
            isTrue,
            reason: '${op.operationId} lacks an anonymous cell',
          );
        }
        final failures = cells.where((c) => c.verdict == 'fail').toList();
        // Visible in the run log.
        for (final c in cells) {
          // ignore: avoid_print
          print(
            'CELL ${c.verdict.padRight(8)} ${c.operationId.padRight(20)} '
            '${c.actor.padRight(36)} expected=${c.expected ?? '-'} '
            'observed=${c.observed} code=${c.code ?? '-'}',
          );
        }
        await writeEvidence(failures.isEmpty ? 'pass' : 'fail');
        expect(
          failures.map(
            (c) =>
                '${c.operationId} ${c.actor} '
                'expected ${c.expected} observed ${c.observed}',
          ),
          isEmpty,
        );
      } catch (error) {
        if (stage != 'complete') await writeEvidence('error', error);
        rethrow;
      }
    },
    skip: enabled ? false : 'set SYMPLY_GATE_API_BASE to run the stand matrix',
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
