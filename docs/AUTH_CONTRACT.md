# Authentication and session contract

This slice uses the Spring Boot OpenAPI at Ionic revision `a6a83fb` as its wire contract. The shared product baseline is the product authority. React Native at `e112797` supplies UI and behavior references. The Worker and Spring Boot expose different DTOs and auth operations.

## Required lifecycle

```text
Splash → restore online identity → sign in or account setup
      → shared onboarding and configured native authentication → Home
```

`signedIn` in the controller represents online identity. The Flutter screen at that boundary is account setup. Local data uses account-scoped encrypted storage and the native authentication behavior defined by the shared requirements and React Native reference. Spring Boot's `User` has no terms or onboarding field. Local setup progress can be recorded per account and backend. Account-wide terms enforcement or cross-device onboarding needs its own API decision and acceptance check.

## API surface

- `POST /v1/auth/login` sends email, password and distinct ECDH/ECDSA P-256 device public keys. It returns `TokenResponse` with camel-case fields and expiry in seconds.
- `POST /v1/auth/refresh` accepts `refreshToken` and returns the rotated pair for the same account and device.
- `POST /v1/auth/logout` uses the bearer access token and returns 204.
- `POST /v1/auth/register` creates an account. It is outside the verified client slice. The pinned Spring Boot spec has no reset-password or accept-terms operation.

The adapter maps RFC 9457 problem responses to fixed client messages and shows one generic error for rejected credentials.

## Secure boundary

```text
AuthTransport → one backend-scoped secure session record → AuthController
```

The secure-store adapter keeps the tokens, expiry, and account/device identifiers in one versioned record. Sign-out removes the visible identity immediately and scopes deletion to that record, with best-effort server revocation. Android emulator testing and the physical iOS contract-fixture gate verify native session write and clear. The physical iOS gate also verifies Secure Enclave key reuse across app processes.

Startup refresh is single-flight within this controller. If the rotate request has an uncertain result, reauthenticate before resuming sync. Retrying a potentially consumed token could revoke its family. A definitive rate-limit response allows a later retry. Offline local-data access follows the shared product baseline SB-LOCK-1 and SB-LOCK-2; online token refresh does not define a separate local unlock policy.

## UI acceptance

- Startup renders a splash while session restore is pending.
- A configured sign-in form accepts one request at a time and produces safe inline errors.
- A valid online session restores to the setup screen. The setup screen identifies its pending state and allows sign-out.
- The entry point enables sign-in when an explicit `SYMPLY_AUTH_API_BASE_URL` is configured and Android reports API 31 or newer or iOS reports an available Secure Enclave. iOS, release and profile require HTTPS. Android debug permits loopback HTTP. The Android minimum SDK stays unchanged.
- Android keeps distinct P-256 agreement and signing handles in its app-scoped Keystore. A backend and canonical login-email hash selects the pair. The method channel returns only the name and public SPKI keys. If a committed pair is incomplete, login fails and waits for a recovery flow.
- iOS stores one versioned Keychain item containing the two opaque Secure Enclave representations for each backend and normalized account. The item is scoped to the unlocked device and uses the app's default access group. Flutter receives canonical public keys only.
- Other platforms and older Android versions require their own providers. Offline restart requires separately verified vault and unlock behavior.

## Isolated Android acceptance

Use a disposable Android 12+ emulator and a dedicated local Spring Boot stack built from the pinned source. Forward its host loopback port to the emulator, then launch the integration case:

```sh
adb -s <emulator-id> reverse tcp:18080 tcp:18080
flutter test integration_test/android_device_auth_test.dart -d <emulator-id> --no-uninstall \
  --dart-define=SYMPLY_AUTH_API_BASE_URL=http://127.0.0.1:18080/v1 \
  --dart-define=SYMPLY_ANDROID_GATE_ID=<unique-fixture-id>
```

The fixture creates a synthetic account and exercises the normal app entry point. For an independent app process on the same emulator and isolated database, force-stop the app between runs and reuse the fixture ID with `--dart-define=SYMPLY_ANDROID_GATE_EXISTING=true`. Keep `--no-uninstall` on both runs so the test runner preserves Android's per-installation Keystore entries. The server device directory must still contain one device with the same key pair, and old access tokens must be rejected after Flutter signs out.

## Physical iOS acceptance

Use an authorized, unlocked iPhone with Developer Mode and a valid development provisioning profile. This case exercises the physical Secure Enclave, the iOS Keychain, and the sign-in screen with synthetic credentials and an in-process Spring Boot wire fixture. Choose a fresh fixture ID of 6 to 24 lowercase letters, digits, or hyphens.

On USB:

```sh
flutter test integration_test/ios_device_auth_test.dart -d <iphone-id> --no-uninstall \
  --dart-define=SYMPLY_IOS_GATE_ID=<unique-fixture-id>
```

For a paired wireless phone, use the Flutter driver:

```sh
flutter drive -d <iphone-id> --debug --publish-port --keep-app-running --no-uninstall-first \
  --target integration_test/ios_device_auth_test.dart \
  --driver integration_test/ios_device_driver.dart \
  --dart-define=SYMPLY_IOS_GATE_ID=<unique-fixture-id>
```

When Xcode device-symbol preparation delays the wireless driver, install and launch a signed profile build directly with CoreDevice:

```sh
symply_iphone='<iphone-id>'
symply_bundle='com.andreitekhtelev.symplyBudgetFlutter'
symply_gate='<unique-fixture-id>'
symply_evidence="$(mktemp -d)"

flutter build ios --profile --target integration_test/ios_device_auth_test.dart \
  --dart-define=SYMPLY_IOS_GATE_ID="$symply_gate"
codesign --verify --strict build/ios/iphoneos/Runner.app
xcrun devicectl device install app --device "$symply_iphone" build/ios/iphoneos/Runner.app
xcrun devicectl device process launch --device "$symply_iphone" --terminate-existing "$symply_bundle"
xcrun devicectl device copy from --device "$symply_iphone" \
  --domain-type appDataContainer --domain-identifier "$symply_bundle" \
  --source "Documents/symply-ios-gate-${symply_gate}-first.json" \
  --destination "$symply_evidence/first.json"
```

Wait for the first phase to report `PASS`. Preserve the installation for the restart. The USB runner stops the app on completion. For the wireless Flutter driver, close the test app between runs. For CoreDevice, `--terminate-existing` targets the test app on launch. Repeat the chosen build or runner command with the same fixture ID and add `--dart-define=SYMPLY_IOS_GATE_RESTART=true`. The second process compares the public keys recorded by the first. With CoreDevice, copy the `-restart.json` result and verify that it reports `PASS` with a different process ID. A live Spring Boot test over trusted HTTPS has its own gate.

## Live iOS authentication acceptance

`integration_test/ios_live_auth_test.dart` uses the normal application entry point, an isolated Spring Boot database, and a trusted HTTPS endpoint. Use a dedicated test backend and a fresh synthetic fixture ID. The first phase creates the account through the API, signs in through the app, verifies the server device directory against the native public keys, and preserves the real Keychain session. The restart phase checks the same key pair, restores the session through normal startup, signs out, verifies that the old access token receives 401, and signs in again with uppercase email using the same server device ID. It then signs out and verifies revocation again.

Build each phase using the profile/CoreDevice procedure above, with these arguments:

```sh
flutter build ios --profile --target integration_test/ios_live_auth_test.dart \
  --dart-define=SYMPLY_IOS_GATE_ID="$symply_gate" \
  --dart-define=SYMPLY_AUTH_API_BASE_URL="$symply_https_endpoint"
```

For the restart, retain the same endpoint and fixture ID and add `--dart-define=SYMPLY_IOS_GATE_RESTART=true`. The result files are `Documents/symply-ios-live-${symply_gate}-first.json` and `Documents/symply-ios-live-${symply_gate}-restart.json`. Each must report `PASS`, `assertions-complete`, and the PID recorded by CoreDevice for that phase. The process IDs must differ. The result files contain sanitized gate metadata. Registration here is API fixture setup. Registration-screen parity requires its own journey.

Keep a temporary HTTPS tunnel running across both phases and close it after recording evidence. Retain the isolated database for inspection. Refresh expiry and replay require dedicated acceptance cases.
