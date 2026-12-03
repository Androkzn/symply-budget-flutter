import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'auth.dart';
import 'native_device_identity.dart';
import 'spring_auth_api.dart';
import '../sync/relay_api.dart';

Future<AuthRuntime> openAuthRuntime(String configuredEndpoint) async {
  final endpoint = Uri.tryParse(configuredEndpoint);
  final isAndroid = defaultTargetPlatform == TargetPlatform.android;
  final isIOS = defaultTargetPlatform == TargetPlatform.iOS;
  const identity = NativeDeviceIdentity();
  if (endpoint == null ||
      !endpoint.hasAuthority ||
      (endpoint.scheme != 'https' && !(isAndroid && kDebugMode)) ||
      kIsWeb ||
      !(isAndroid || isIOS) ||
      !await identity.isSupported()) {
    return AuthRuntime(AuthController(sessionStore: MemorySessionStore()));
  }

  final client = http.Client();
  try {
    final api = SpringAuthApi(baseUri: endpoint, client: client);
    final controller = AuthController(
      sessionStore: SecureSessionStore(apiBaseUri: api.baseUri),
      transport: api,
      deviceRegistration: (email) => identity.forAccount(api.baseUri, email),
    );
    return AuthRuntime(
      controller,
      client,
      api.baseUri,
      AuthenticatedRelay(
        controller: controller,
        api: RelayApi(baseUri: api.baseUri, client: client),
      ),
    );
  } on AuthFailure {
    client.close();
    return AuthRuntime(AuthController(sessionStore: MemorySessionStore()));
  }
}

class AuthRuntime {
  AuthRuntime(this.controller, [this._client, this.backend, this.relay]);

  final AuthController controller;
  final Uri? backend;
  final AuthenticatedRelay? relay;
  final http.Client? _client;

  void dispose() {
    controller.dispose();
    _client?.close();
  }
}
