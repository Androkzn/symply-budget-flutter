import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/auth/auth_bootstrap.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('symply_budget/device_identity');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  test(
    'requests no platform capability without an explicit endpoint',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => fail('Unexpected platform call'),
      );
      final runtime = await openAuthRuntime('');
      addTearDown(runtime.dispose);
      expect(runtime.controller.canSignIn, isFalse);
      expect(runtime.relay, isNull);
    },
  );

  test('stays disabled when Android reports no device-key support', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'isSupported');
      return false;
    });
    final runtime = await openAuthRuntime('https://api.example.test');
    addTearDown(runtime.dispose);
    expect(runtime.controller.canSignIn, isFalse);
    expect(runtime.relay, isNull);
  });

  test(
    'rejects non-loopback cleartext even with Android key support',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async => true);
      final runtime = await openAuthRuntime('http://api.example.test');
      addTearDown(runtime.dispose);
      expect(runtime.controller.canSignIn, isFalse);
      expect(runtime.relay, isNull);
    },
  );

  test('supports an explicitly configured HTTPS endpoint on Android', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'isSupported');
      return true;
    });
    final runtime = await openAuthRuntime('https://api.example.test');
    addTearDown(runtime.dispose);
    expect(runtime.controller.canSignIn, isTrue);
    expect(runtime.relay, isNotNull);
  });

  test('supports iOS HTTPS only when Secure Enclave is available', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    var supported = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'isSupported');
      return supported;
    });
    final unavailable = await openAuthRuntime('https://api.example.test');
    addTearDown(unavailable.dispose);
    expect(unavailable.controller.canSignIn, isFalse);

    supported = true;
    final available = await openAuthRuntime('https://api.example.test');
    addTearDown(available.dispose);
    expect(available.controller.canSignIn, isTrue);
    expect(available.relay, isNotNull);
  });

  test('rejects iOS cleartext, including debug loopback', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => fail('Unexpected platform call'),
    );
    final runtime = await openAuthRuntime('http://127.0.0.1:18080/v1');
    addTearDown(runtime.dispose);
    expect(runtime.controller.canSignIn, isFalse);
    expect(runtime.relay, isNull);
  });
}
