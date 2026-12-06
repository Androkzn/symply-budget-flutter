import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/ai/ai_connection.dart';
import 'package:symply_budget_flutter/ai/ai_entitlement.dart';
import 'package:symply_budget_flutter/ai/ai_key_vault.dart';
import 'package:symply_budget_flutter/ai/ai_preferences.dart';
import 'package:symply_budget_flutter/ai/ai_provider.dart';
import 'package:symply_budget_flutter/backup/backup.dart';
import 'package:symply_budget_flutter/domain/budget.dart';
import 'package:symply_budget_flutter/export/budget_export.dart';
import 'package:symply_budget_flutter/sync/durable_outbox.dart';
import 'package:symply_budget_flutter/sync/crypto.dart';
import 'package:symply_budget_flutter/vault/encrypted_vault.dart';

import '../export/budget_export_test.dart' show fixture;
import '../vault/encrypted_vault_test.dart' show Fixture;

// Synthetic, key-shaped sentinel (never a real credential).
const secret = 'sk-ant-SENTINEL0123456789abcdefXYZ';
const secret2 = 'sk-proj-ROTATED9876543210zyxwvu';
final now = DateTime.utc(2026, 12, 5, 12);

class MemoryAiStore implements AiSecureStore {
  final data = <String, String>{};
  Object? failRead, failWrite, failDelete;
  String? failOnKeyContaining;
  @override
  Future<String?> read(String key) async {
    if (failRead != null) throw failRead!;
    return data[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (failWrite != null) throw failWrite!;
    if (failOnKeyContaining != null && key.contains(failOnKeyContaining!)) {
      throw StateError('write refused for $key');
    }
    data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (failDelete != null) throw failDelete!;
    data.remove(key);
  }
}

class Rig {
  final store = MemoryAiStore();
  final logs = <String>[];
  late final vault = AiKeyVault(store, log: logs.add);
  late final prefs = AiPreferences(store);
  late final conn = AiConnections(
    store: store,
    vault: vault,
    preferences: prefs,
  );
}

AiGateDecision gate({
  bool features = true,
  bool provider = true,
  AiEntitlementSnapshot? snapshot,
  bool online = true,
  bool key = true,
  bool consent = true,
  DateTime? at,
  bool useDefaultSnapshot = true,
}) => evaluateAiGate(
  aiFeaturesEnabled: features,
  providerEnabled: provider,
  snapshot:
      snapshot ??
      (useDefaultSnapshot
          ? AiEntitlementSnapshot(canUseAi: true, fetchedAt: now)
          : null),
  online: online,
  hasKey: key,
  hasCurrentConsent: consent,
  now: at ?? now,
);

void main() {
  group('consent flow (RN connect.tsx:90,157-161)', () {
    test('connect without acknowledgement stores nothing', () async {
      final r = Rig();
      await expectLater(
        r.conn.connect(
          AiProvider.anthropic,
          secret,
          acknowledged: false,
          now: now,
        ),
        throwsA(
          isA<AiAccessException>().having(
            (e) => e.code,
            'code',
            'consent_required',
          ),
        ),
      );
      expect(r.store.data, isEmpty);
    });

    test(
      'connect stores key and versioned consent; connected only with both',
      () async {
        final r = Rig();
        await r.conn.connect(
          AiProvider.anthropic,
          '  $secret \n',
          acknowledged: true,
          now: now,
        );
        expect(await r.vault.getKey(AiProvider.anthropic), secret); // trimmed
        final c = (await r.conn.consent(AiProvider.anthropic))!;
        expect(c.version, aiConsentVersion);
        expect(c.acceptedAt, now);
        expect(await r.conn.isConnected(AiProvider.anthropic), isTrue);
        expect(await r.conn.isConnected(AiProvider.openai), isFalse);
      },
    );

    test('consent is per provider', () async {
      final r = Rig();
      await r.conn.connect(
        AiProvider.openai,
        secret2,
        acknowledged: true,
        now: now,
      );
      expect(await r.conn.consent(AiProvider.gemini), isNull);
    });

    test('re-key keeps the original consent record untouched', () async {
      final r = Rig();
      await r.conn.connect(
        AiProvider.anthropic,
        secret,
        acknowledged: true,
        now: now,
      );
      final before = r
          .store
          .data[r.store.data.keys.firstWhere((k) => k.contains('consent'))];
      await r.conn.replaceKey(AiProvider.anthropic, secret2);
      final after = r
          .store
          .data[r.store.data.keys.firstWhere((k) => k.contains('consent'))];
      expect(after, before);
      expect(await r.vault.getKey(AiProvider.anthropic), secret2);
    });

    test('re-key without recorded or current consent fails closed', () async {
      final r = Rig();
      await expectLater(
        r.conn.replaceKey(AiProvider.anthropic, secret),
        throwsA(isA<AiAccessException>()),
      );
      await r.conn.connect(
        AiProvider.anthropic,
        secret,
        acknowledged: true,
        now: now,
      );
      final ck = r.store.data.keys.firstWhere((k) => k.contains('consent'));
      r.store.data[ck] = jsonEncode({
        'version': '2020-01-01',
        'acceptedAt': now.toIso8601String(),
      });
      expect(await r.conn.isConnected(AiProvider.anthropic), isFalse);
      await expectLater(
        r.conn.replaceKey(AiProvider.anthropic, secret2),
        throwsA(isA<AiAccessException>()),
      );
      r.store.data[ck] = '{not json';
      expect(await r.conn.consent(AiProvider.anthropic), isNull);
    });

    test('consent write failure rolls the key back', () async {
      final r = Rig();
      r.store.failOnKeyContaining = '.ai.consent.';
      await expectLater(
        r.conn.connect(
          AiProvider.anthropic,
          secret,
          acknowledged: true,
          now: now,
        ),
        throwsA(isA<AiAccessException>()),
      );
      expect(r.store.data, isEmpty);
    });
  });

  group('key lifecycle', () {
    test('rejects short keys (RN connect.tsx:89-90)', () async {
      final r = Rig();
      await expectLater(
        r.vault.setKey(AiProvider.openai, '  short  '),
        throwsA(isA<AiKeyVaultException>()),
      );
      expect(r.store.data, isEmpty);
    });

    test('key lives only under the env+provider scoped secure key', () async {
      final r = Rig();
      await r.conn.connect(
        AiProvider.gemini,
        secret,
        acknowledged: true,
        now: now,
      );
      await r.conn.chooseModel(AiProvider.gemini, 'gemini-3-flash-preview');
      await r.conn.chooseProvider(AiProvider.gemini);
      final holders = r.store.data.entries.where(
        (e) => e.value.contains(secret),
      );
      expect(holders.map((e) => e.key), [
        r.vault.storageKey(AiProvider.gemini),
      ]);
      expect(
        r.vault.storageKey(AiProvider.gemini),
        'symply.budget.production.ai.key.gemini',
      );
    });

    test('delete removes key, consent, model and active provider', () async {
      final r = Rig();
      await r.conn.connect(
        AiProvider.openai,
        secret,
        acknowledged: true,
        now: now,
      );
      await r.conn.chooseModel(AiProvider.openai, 'gpt-x');
      await r.conn.chooseProvider(AiProvider.openai);
      await r.conn.delete(AiProvider.openai);
      expect(r.store.data, isEmpty);
      expect(await r.vault.hasKey(AiProvider.openai), isFalse);
    });

    test('delete failure is reported, not swallowed', () async {
      final r = Rig();
      await r.conn.connect(
        AiProvider.openai,
        secret,
        acknowledged: true,
        now: now,
      );
      r.store.failDelete = StateError('boom $secret');
      await expectLater(
        r.conn.delete(AiProvider.openai),
        throwsA(isA<AiKeyVaultException>()),
      );
    });

    test(
      'model choice: trim, clear, requires connection, unknown values ignored',
      () async {
        final r = Rig();
        await expectLater(
          r.conn.chooseModel(AiProvider.openai, 'm'),
          throwsA(isA<AiAccessException>()),
        );
        await r.conn.connect(
          AiProvider.openai,
          secret,
          acknowledged: true,
          now: now,
        );
        await r.conn.chooseModel(AiProvider.openai, '  gpt-x ');
        expect(await r.prefs.getPreferredModel(AiProvider.openai), 'gpt-x');
        await r.conn.chooseModel(AiProvider.openai, null);
        expect(await r.prefs.getPreferredModel(AiProvider.openai), isNull);
        r.store.data['symply.budget.production.ai.active-provider'] = 'mistral';
        expect(await r.prefs.getPreferredProvider(), isNull);
        r.store.failRead = StateError('x');
        expect(await r.prefs.getPreferredModel(AiProvider.openai), isNull);
      },
    );

    test('read failure throws instead of reporting "no key"', () async {
      final r = Rig();
      r.store.failRead = StateError('locked');
      await expectLater(
        r.vault.getKey(AiProvider.openai),
        throwsA(isA<AiKeyVaultException>()),
      );
      await expectLater(
        r.vault.hasKey(AiProvider.openai),
        throwsA(isA<AiKeyVaultException>()),
      );
    });

    test('staging and production never share a key', () async {
      final store = MemoryAiStore();
      await AiKeyVault(
        store,
        production: false,
      ).setKey(AiProvider.openai, secret);
      expect(await AiKeyVault(store).getKey(AiProvider.openai), isNull);
    });
  });

  group('the key never leaks', () {
    test('exceptions and logs from a store that echoes the key', () async {
      final r = Rig();
      r.store.failWrite = StateError('platform said: bad value $secret');
      Object? caught;
      try {
        await r.vault.setKey(AiProvider.anthropic, secret);
      } catch (e) {
        caught = e;
      }
      r.store.failWrite = null;
      r.store.failRead = StateError('read $secret');
      try {
        await r.vault.getKey(AiProvider.anthropic);
      } catch (e) {
        caught = '$caught|$e';
      }
      r.store.failRead = null;
      r.store.failDelete = StateError('del $secret');
      try {
        await r.vault.deleteKey(AiProvider.anthropic);
      } catch (e) {
        caught = '$caught|$e';
      }
      expect(caught.toString(), isNot(contains(secret)));
      expect(caught.toString(), isNot(contains('sk-')));
      expect(r.logs, isNotEmpty);
      expect(r.logs.join('\n'), isNot(contains(secret)));
      for (final e in [
        const AiKeyVaultException('keychain_write'),
        const AiAccessException('consent_required'),
      ]) {
        expect('$e', isNot(contains('sk-')));
      }
    });

    test('scrubProviderSecrets (RN aiProviderSecrets.ts:24-37)', () {
      expect(
        scrubProviderSecrets('bad $secret here', secret),
        'bad [redacted-key] here',
      );
      expect(
        scrubProviderSecrets('x sk-ant-abcdefgh12 y'),
        'x [redacted-key] y',
      );
      expect(
        scrubProviderSecrets('k AIzaSyABCDEFGHIJKL z'),
        'k [redacted-key] z',
      );
      expect(
        scrubProviderSecrets('https://h/v1?key=abc123&alt=json'),
        'https://h/v1?key=[redacted-key]&alt=json',
      );
      expect(
        scrubProviderSecrets('a+b.c*d', 'a+b.c*d'),
        'a+b.c*d',
      ); // < 8 chars: not targeted
      expect(
        scrubProviderSecrets('x a+b.c*dEFGH y', 'a+b.c*dEFGH'),
        'x [redacted-key] y',
      );
    });

    test(
      'vault ledger, relay outbox, backup payload and export hold no key',
      () async {
        final r = Rig();
        await r.conn.connect(
          AiProvider.anthropic,
          secret,
          acknowledged: true,
          now: now,
        );

        // Encrypted vault ledger + relay outbox.
        final io = Fixture();
        const id = '00000000-0000-4000-8000-';
        final device = '${id}000000000001', member = '${id}000000000002';
        final vault = await io.open(userId: member);
        addTearDown(vault.lock);
        BudgetOp op(int n) => BudgetOp(
          opId: '$id${(100 + n).toString().padLeft(12, '0')}',
          hlc: HlcClock(device).send(n).stamp,
          deviceId: device,
          memberId: member,
          entity: EntityKind.settings,
          entityId: 'settings',
          action: OpAction.upsert,
          fields: {'name': 'Synthetic operation $n'},
        );
        await vault.createDevice({
          'version': 1,
          'deviceId': device,
          'memberId': member,
          'ledger': BudgetState.fold([op(1), op(2)]).toJson(),
        });
        final outbox = DurableOutbox(
          vault: vault,
          householdId: '${id}000000000003',
          deviceId: device,
          memberId: member,
        );
        await outbox.initialize(await generateHdk(1));
        await outbox.enqueue(op(1), sign: (h, m) async => List.filled(64, 1));
        final root = jsonEncode(await vault.readDevice());
        final queued = jsonEncode([
          for (final u in await outbox.pending()) u.toJson(),
        ]);
        final stores = [
          root,
          queued,
          ...io.secure.data.values,
          ...io.snapshots.data.values,
        ].join('\n');
        expect(stores, isNot(contains(secret)));
        expect(
          stores,
          isNot(contains(r.vault.storageKey(AiProvider.anthropic))),
        );

        // Backup payload (plaintext form, before encryption).
        final payload = BackupPayload.forState(
          state: BudgetState.fold([op(1)]),
          householdId: '${id}000000000003',
          deviceId: device,
          keyEpoch: 1,
          createdAt: now.toIso8601String(),
        );
        expect(
          jsonEncode(payload.toJson(bundle: false)),
          isNot(contains(secret)),
        );

        // Export tables.
        final c = await fixture();
        final tables = budgetExportTables(
          c.view,
          selected: ExportSection.values.toSet(),
          exportedAt: now,
        );
        final dump = jsonEncode([
          for (final t in tables) {'n': t.name, 'h': t.headers, 'r': t.rows},
        ]);
        expect(dump, isNot(contains(secret)));
        expect(dump, isNot(contains('ai.key')));
      },
    );
  });

  group('entitlement gate fails closed', () {
    test('baseline allows only when every proof is present', () {
      expect(gate().allowed, isTrue);
    });

    test('each missing proof denies with its own reason', () {
      expect(gate(features: false).reason, AiDenial.featuresOff);
      expect(gate(provider: false).reason, AiDenial.providerOff);
      expect(gate(useDefaultSnapshot: false).reason, AiDenial.unknown);
      expect(gate(online: false).reason, AiDenial.offline);
      expect(gate(key: false).reason, AiDenial.noKey);
      expect(gate(consent: false).reason, AiDenial.noConsent);
      expect(
        gate(
          snapshot: AiEntitlementSnapshot(
            canUseAi: false,
            fetchedAt: now,
            denialReason: 'AI_ACCESS_REQUIRED',
          ),
        ).reason,
        AiDenial.serverDenied,
      );
      expect(
        gate(
          snapshot: AiEntitlementSnapshot(
            canUseAi: false,
            fetchedAt: now,
            denialReason: 'SOMETHING_NEW',
          ),
        ).allowed,
        isFalse,
      );
    });

    test('expired lease and stale or future snapshots deny', () {
      expect(
        gate(
          snapshot: AiEntitlementSnapshot(
            canUseAi: true,
            fetchedAt: now,
            leaseExpiresAt: now,
          ),
        ).reason,
        AiDenial.leaseExpired,
      );
      expect(
        gate(
          snapshot: AiEntitlementSnapshot(
            canUseAi: true,
            fetchedAt: now,
            leaseExpiresAt: now.add(const Duration(minutes: 1)),
          ),
        ).allowed,
        isTrue,
      );
      expect(
        gate(at: now.add(const Duration(minutes: 16))).reason,
        AiDenial.stale,
      );
      expect(
        gate(at: now.subtract(const Duration(minutes: 1))).reason,
        AiDenial.stale,
      );
    });

    test('settings entry mirrors RN useAIAccessEntry', () {
      AiAccessEntry e({
        bool ai = true,
        bool byok = true,
        bool sub = false,
        AiProvider? active,
        Set<AiProvider> c = const {},
      }) => aiAccessEntry(
        aiFeaturesEnabled: ai,
        byokEnabled: byok,
        subscriptionsEnabled: sub,
        activeProvider: active,
        connected: c,
      );
      expect(e(ai: false).show, isFalse);
      expect(e(byok: false).show, isFalse);
      expect(e(byok: false, sub: true).show, isTrue);
      expect(e().route, '/ai-access');
      expect(e().subtitle, 'Connect OpenAI, Claude, or Gemini');
      expect(e(c: {AiProvider.openai}).title, 'Manage AI access');
      expect(
        e(c: {AiProvider.openai}, active: AiProvider.openai).subtitle,
        'OpenAI active',
      );
    });
  });
}
