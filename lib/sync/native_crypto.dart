import '../auth/native_device_identity.dart';
import '../domain/validation.dart';
import 'crypto.dart';

/// Account-scoped callbacks for seal/envelope operations. Handles identify the
/// enrolled device; private keys remain committed in Keychain/Keystore. This
/// adapter never enrolls keys and never falls back to Dart P-256 verification.
class NativeSyncCrypto {
  NativeSyncCrypto({
    required this.backend,
    required String email,
    required this.deviceId,
    this.identity = const NativeDeviceIdentity(),
  }) : email = email.trim() {
    final loopback = const {
      'localhost',
      '127.0.0.1',
      '::1',
    }.contains(backend.host);
    if (!(backend.scheme == 'https' ||
            (backend.scheme == 'http' && loopback)) ||
        !backend.hasAuthority ||
        backend.host.isEmpty ||
        backend.userInfo.isNotEmpty ||
        backend.hasQuery ||
        backend.hasFragment ||
        !isUuid(deviceId) ||
        this.email.isEmpty ||
        this.email.contains('\u0000')) {
      throw const CryptoError('key.invalid_scope');
    }
  }

  final Uri backend;
  final String email;
  final String deviceId;
  final NativeDeviceIdentity identity;

  String get keyHandle => deviceId;

  Future<List<int>> sign(String handle, List<int> message) {
    _checkHandle(handle);
    return identity.sign(backend, email, message);
  }

  Future<List<int>> agree(String handle, List<int> peerSpki) {
    _checkHandle(handle);
    return identity.agree(backend, email, toBase64Url(peerSpki));
  }

  Future<bool> verify(List<int> message, List<int> signature, List<int> spki) =>
      identity.verify(
        publicKey: toBase64Url(spki),
        message: message,
        signature: signature,
      );

  void _checkHandle(String handle) {
    if (handle != deviceId) throw const CryptoError('key.invalid_handle');
  }
}
