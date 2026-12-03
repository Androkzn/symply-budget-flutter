// Real native secure-session + HTTPS authenticated-relay component journey.
// Uses a fresh synthetic identity and isolated Keychain service; never clears
// the normal app session, active vault pointer, or another account's records.
// This is not a UI acceptance substitute for ios_registration_test.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/auth/native_device_identity.dart';
import 'package:symply_budget_flutter/auth/spring_auth_api.dart';
import 'package:symply_budget_flutter/sync/relay_api.dart';

const _run = String.fromEnvironment('SYMPLY_IOS_GATE_ID');
const _endpoint = String.fromEnvironment('SYMPLY_AUTH_API_BASE_URL');
String _stage = 'configuration';
bool _enabled = false;
final _checks = <String, bool>{};
File get _reportFile => File(
  '${Directory.systemTemp.parent.path}/Documents/symply-ios-auth-relay-$_run.json',
);
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  unawaited(
    binding.allTestsPassed.future.then(
      (passed) =>
          _report(passed && _stage == 'assertions-complete' ? 'PASS' : 'FAIL'),
    ),
  );
  testWidgets(
    'native session registration rotation relay and signout use real backend',
    (tester) async {
      try {
        _require(Platform.isIOS && RegExp(r'^[a-z0-9-]{6,24}$').hasMatch(_run));
        _require(!_reportFile.existsSync());
        final endpoint = Uri.parse(_endpoint);
        _require(endpoint.scheme == 'https' && endpoint.host.isNotEmpty);
        _enabled = true;
        _reach('native-identity');
        const identity = NativeDeviceIdentity();
        _require(await identity.isSupported());
        final client = http.Client();
        addTearDown(client.close);
        final api = SpringAuthApi(baseUri: endpoint, client: client);
        final storage = FlutterSecureStorage(
          iOptions: IOSOptions(
            accountName: 'symply.auth.relay.gate.$_run',
            accessibility: KeychainAccessibility.unlocked_this_device,
          ),
        );
        final store = SecureSessionStore(
          apiBaseUri: api.baseUri,
          storage: storage,
        );
        _require(await store.read() == null);
        _check('isolatedEmptyNativeStore');
        final controller = AuthController(
          sessionStore: store,
          transport: api,
          deviceRegistration: (email) =>
              identity.forAccount(api.baseUri, email),
        );
        addTearDown(controller.dispose);
        await controller.restore();
        _require(controller.status == AuthStatus.signedOut);
        _reach('real-registration-and-login');
        final email = 'ios-relay-$_run@example.test';
        final password = 'Gate-only-88!$_run-7nLpQ';
        await controller.register(
          displayName: 'iOS relay acceptance',
          email: email,
          password: password,
          confirmation: password,
        );
        _require(
          controller.status == AuthStatus.signedIn &&
              controller.user != null &&
              controller.deviceId != null,
        );
        final first = await store.read();
        _require(
          first != null &&
              first.session.user.id == controller.user!.id &&
              first.session.deviceId == controller.deviceId,
        );
        _check('realAccountAndNativeSession');
        final relay = AuthenticatedRelay(
          controller: controller,
          api: RelayApi(baseUri: api.baseUri, client: client),
        );
        _reach('typed-relay-household');
        _require((await relay.households()).isEmpty);
        final household = await relay.createHousehold();
        _require(
          household.role == 'OWNER' &&
              household.currentKeyEpoch == 1 &&
              household.lastSeq == 0,
        );
        final listed = await relay.households();
        _require(listed.length == 1 && listed.single.id == household.id);
        final directory = await relay.members(household.id);
        _require(
          directory.length == 1 &&
              directory.single.userId == controller.user!.id &&
              directory.single.devices.any(
                (device) => device.id == controller.deviceId,
              ),
        );
        _check('typedRelayBoundToSessionDevice');
        _reach('real-refresh-rotation');
        final before = await store.read();
        _require(before != null);
        _require(await controller.ensureOnlineSession(forceRefresh: true));
        final rotated = await store.read();
        _require(rotated != null);
        _require(
          rotated!.session.refreshToken != before!.session.refreshToken &&
              rotated.session.accessToken != before.session.accessToken,
        );
        _require(
          rotated.session.deviceId == first!.session.deviceId &&
              rotated.session.user.id == first.session.user.id,
        );
        _require((await relay.household(household.id)).id == household.id);
        _check('rotatedSessionPersistedAndUsed');
        _reach('signout');
        await controller.signOut();
        _require(
          controller.status == AuthStatus.signedOut &&
              controller.user == null &&
              await store.read() == null,
        );
        _check('nativeStoreClearedOnSignout');
        final me = api.baseUri.replace(path: '${api.baseUri.path}/me');
        final response = await client
            .get(
              me,
              headers: {
                'Authorization': 'Bearer ${rotated.session.accessToken}',
              },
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
        _check('serverRevokedAndRelayDenied');
        _stage = 'assertions-complete';
      } catch (_) {
        _report('FAIL');
        fail('Native authenticated relay gate failed at $_stage.');
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

void _require(bool condition) {
  if (!condition) throw StateError('Native relay check failed.');
}

void _check(String name) {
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
      'status': verdict,
      'verdict': verdict,
      'stage': _stage,
      'checks': _checks,
      'transport': 'real-https',
      'store': 'isolated-native-keychain-service',
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    }),
    flush: true,
  );
  temp.renameSync(_reportFile.path);
}
