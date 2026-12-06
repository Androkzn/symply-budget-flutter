/// The channel is used from `lib/auth/native_device_identity.dart` and
/// `lib/sync/native_crypto.dart` in the app; this package only carries the
/// Android implementation so that every FlutterEngine registers it.
library;

/// MethodChannel name served by `DeviceIdentityPlugin` on Android.
const deviceIdentityChannelName = 'symply_budget/device_identity';
