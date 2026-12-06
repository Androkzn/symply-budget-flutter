import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'vault_lock.dart';

export 'vault_lock.dart' show VaultBusy, VaultLock;

enum VaultStatus { missing, locked, unlocked, destroyed }

sealed class VaultException implements Exception {
  const VaultException();
}

class VaultInvalidPin extends VaultException {
  const VaultInvalidPin();
}

class VaultWrongPin extends VaultException {
  const VaultWrongPin(this.failures, this.retryAfter);
  final int failures;
  final Duration retryAfter;
}

class VaultRetryRequired extends VaultException {
  const VaultRetryRequired(this.retryAfter);
  final Duration retryAfter;
}

class VaultDestroyed extends VaultException {
  const VaultDestroyed();
}

class VaultCorrupted extends VaultException {
  const VaultCorrupted();
}

class VaultLocked extends VaultException {
  const VaultLocked();
}

class VaultAlreadyExists extends VaultException {
  const VaultAlreadyExists();
}

class VaultLegacyFormat extends VaultException {
  const VaultLegacyFormat();
}

class VaultNotFound extends VaultException {
  const VaultNotFound();
}

/// Stores a scoped device key or preserved legacy wrapped-key metadata.
/// Budget plaintext and user credentials are never stored here.
/// A write must replace the record atomically or throw.
abstract interface class VaultSecureStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

/// Only encrypted envelopes cross this boundary. Implementations must atomically
/// replace the previous snapshot; an interrupted write must preserve it.
abstract interface class VaultSnapshotStore {
  Future<String?> read(String name);
  Future<void> writeAtomically(String name, String ciphertext);
}

class _NativeSecureStore implements VaultSecureStore {
  static const storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
    mOptions: MacOsOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );

  @override
  Future<String?> read(String key) => storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      storage.write(key: key, value: value);
}

/// Native same-directory rename gives readers the old or new complete snapshot.
/// Temporary files also contain ciphertext only; flush precedes rename.
class FileVaultSnapshotStore implements VaultSnapshotStore {
  FileVaultSnapshotStore(this.directory);
  final Directory directory;

  File _file(String name) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(name)) {
      throw ArgumentError('Invalid vault filename');
    }
    return File('${directory.path}/$name.vault');
  }

  @override
  Future<String?> read(String name) async {
    final file = _file(name);
    try {
      return utf8.decode(await file.readAsBytes());
    } on FormatException {
      throw const VaultCorrupted();
    } on FileSystemException catch (error) {
      if (error.osError?.errorCode == 2) return null;
      rethrow;
    }
  }

  @override
  Future<void> writeAtomically(String name, String ciphertext) async {
    await directory.create(recursive: true);
    final target = _file(name);
    final temporary = File('${target.path}.${_encode(_randomBytes(16))}.tmp');
    try {
      await temporary.writeAsString(ciphertext, flush: true);
      await temporary.rename(target.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }
}

class _SharedVault {
  Future<void> tail = Future<void>.value();
  SecretKeyData? dek;
  String? wrappedIdentity;

  void clear() {
    dek?.destroy();
    dek = null;
    wrappedIdentity = null;
  }
}

/// Encrypted local snapshots. v1 PIN wrapping is an experimental legacy format;
/// normal v2 records use a random key in OS secure storage, without an app PIN.
///
/// All handles for the same secure-store instance and scope serialize operations
/// and share a key. Other isolates/processes (the background wake) are
/// excluded from writes and rounds by [exclusion], not by this queue.
/// No plaintext snapshots are retained here. The caller must discard returned
/// plaintext and its own UI state when locking/backgrounding/signing out.
class EncryptedVault {
  EncryptedVault._(
    this._scope,
    this._name,
    this._secure,
    this._snapshots,
    this._iterations, [
    this.exclusion,
  ]) : _shared = (_scopes[_secure] ??= <String, _SharedVault>{}).putIfAbsent(
         _name,
         _SharedVault.new,
       );

  static const productionIterations = 600000;
  static final _nativeSecure = _NativeSecureStore();
  static final _scopes = Expando<Map<String, _SharedVault>>();

  /// Local wipe (lib/data/local_wipe.dart): drop every DEK cached in memory
  /// for the OS secure store, so nothing survives the erased Keychain entry.
  static void forgetNativeKeys() {
    for (final shared in _scopes[_nativeSecure]?.values ?? <_SharedVault>[]) {
      shared.clear();
    }
  }

  static final _aes = AesGcm.with256bits();

  final String _scope;
  final String _name;
  final VaultSecureStore _secure;
  final VaultSnapshotStore _snapshots;
  final int _iterations;
  final _SharedVault _shared;

  /// Cross-isolate/process exclusion for this vault's directory (AC-BG-01):
  /// every write holds it, and a sync round holds it for the whole round. Null
  /// for injected in-memory stores.
  final VaultLock? exclusion;

  /// How long a write waits for another engine's round before [VaultBusy].
  static const writeWait = Duration(seconds: 30);
  String get _key => 'symply.vault.v1.$_name';

  static Future<EncryptedVault> open({
    required Uri backend,
    required String userId,
  }) async {
    final scope = _scopeFor(backend, userId);
    final name = await _hash(scope);
    final vaults = await _productionDirectory();
    return EncryptedVault._(
      scope,
      name,
      _nativeSecure,
      FileVaultSnapshotStore(vaults),
      productionIterations,
      VaultLock.forDirectory(vaults),
    );
  }

  static Future<Directory> _productionDirectory() async => Directory(
    '${(await getApplicationSupportDirectory()).path}/encrypted-vaults',
  );

  /// The exclusion every production vault handle uses (one per directory).
  static Future<VaultLock> productionExclusion() async =>
      VaultLock.forDirectory(await _productionDirectory());

  /// Real cryptography with injected I/O/clock; production never accepts a KDF
  /// override or trusts an iteration count supplied by a stored record.
  @visibleForTesting
  static Future<EncryptedVault> forTesting({
    required Uri backend,
    required String userId,
    required VaultSecureStore secureStore,
    required VaultSnapshotStore snapshotStore,
    int iterations = productionIterations,
    DateTime Function()? now,
    VaultLock? exclusion,
  }) async {
    if (iterations < 1 || iterations > 10000000) {
      throw ArgumentError.value(iterations, 'iterations');
    }
    final scope = _scopeFor(backend, userId);
    return EncryptedVault._(
      scope,
      await _hash(scope),
      secureStore,
      snapshotStore,
      iterations,
      exclusion,
    );
  }

  static String _scopeFor(Uri backend, String userId) {
    if (!backend.hasScheme ||
        backend.host.isEmpty ||
        userId.isEmpty ||
        backend.toString().contains('\u0000') ||
        userId.contains('\u0000')) {
      throw ArgumentError('A backend and account identity are required');
    }
    return '${backend.toString()}\u0000$userId';
  }

  static Future<String> _hash(String scope) async =>
      (await Sha256().hash(utf8.encode(scope))).bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();

  List<int> _aad(String purpose) => utf8.encode('sb:vault:$purpose:v1:$_scope');

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _shared.tail.then((_) async {
      try {
        return await action();
      } on VaultBusy {
        // Nothing was read or written: keep the key, the caller retries.
        rethrow;
      } catch (_) {
        _shared.clear();
        rethrow;
      }
    });
    _shared.tail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace s) {},
    );
    return result;
  }

  /// A serialized write that also excludes other isolates/processes.
  Future<T> _write<T>(Future<T> Function() action) => _serial(() {
    final held = exclusion;
    return held == null ? action() : held.guard(action, wait: writeWait);
  });

  Future<bool> exists() async => await status() != VaultStatus.missing;

  Future<VaultStatus> status() => _serial(() async {
    final record = await _readRecord();
    if (record == null) return VaultStatus.missing;
    if (record['failures'] == 10) return VaultStatus.destroyed;
    final snapshot = await _snapshots.read(_name);
    if (record['v'] == 2 && record['pending'] == true && snapshot == null) {
      return VaultStatus.missing;
    }
    _snapshot(snapshot);
    return _shared.dek == null ? VaultStatus.locked : VaultStatus.unlocked;
  });

  /// New normal flow: the OS protects this random key at rest. No custom PIN
  /// or mandatory biometric prompt is introduced by the application.
  Future<void> createDevice(Map<String, dynamic> initial) => _write(() async {
    final previous = await _readRecord();
    if (previous != null &&
        !(previous['v'] == 2 &&
            previous['pending'] == true &&
            await _snapshots.read(_name) == null)) {
      throw const VaultAlreadyExists();
    }
    final bytes = previous == null
        ? _randomBytes(32)
        : _decode(previous['key'], 32);
    final dek = SecretKeyData(bytes.toList(), overwriteWhenDestroyed: true);
    final encodedKey = _encode(bytes);
    bytes.fillRange(0, bytes.length, 0);
    final plain = utf8.encode(jsonEncode(initial));
    try {
      // Preserve the key before any ciphertext can become durable. The pending
      // marker allows retry with the same key if the initial file write fails.
      if (previous == null) {
        await _secure.write(
          _key,
          jsonEncode({'v': 2, 'key': encodedKey, 'pending': true}),
        );
      }
      await _snapshots.writeAtomically(_name, await _seal(plain, dek, 1));
      await _secure.write(
        _key,
        jsonEncode({'v': 2, 'key': encodedKey, 'pending': false}),
      );
      _shared.dek = dek;
      _shared.wrappedIdentity = await _hash(encodedKey);
    } catch (_) {
      dek.destroy();
      rethrow;
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  });

  Future<bool> get usesDeviceStorage =>
      _serial(() async => (await _requiredRecord())['v'] == 2);

  Future<Map<String, dynamic>> openDevice() => _serial(() async {
    _shared.clear();
    final record = await _requiredRecord();
    if (record['v'] != 2) throw const VaultLegacyFormat();
    final bytes = _decode(record['key'], 32);
    final dek = SecretKeyData(bytes.toList(), overwriteWhenDestroyed: true);
    bytes.fillRange(0, bytes.length, 0);
    try {
      final snapshot = await _decrypt(
        _snapshot(await _snapshots.read(_name)),
        dek,
      );
      _shared.dek = dek;
      _shared.wrappedIdentity = await _hash(record['key'] as String);
      if (record['pending'] == true) {
        await _secure.write(_key, jsonEncode({...record, 'pending': false}));
      }
      return snapshot;
    } catch (_) {
      dek.destroy();
      rethrow;
    }
  });

  /// Compatibility harness only; never called from the normal app flow/UI.
  /// Callers must prove the precise synthetic fixture scope before invoking it.
  /// Snapshot ciphertext and the original wrapped key record are retained.
  @visibleForTesting
  Future<Map<String, dynamic>> migrateLegacyFixture(String pin) =>
      _serial(() async {
        _shared.clear();
        final record = await _requiredRecord();
        if (record['v'] != 1 || record['wrapped'] is! Map<String, dynamic>) {
          throw const VaultLegacyFormat();
        }
        final wrapped = record['wrapped'] as Map<String, dynamic>;
        final kek = await _derive(pin, _decode(wrapped['salt'], 16));
        SecretKeyData? dek;
        List<int>? bytes;
        try {
          bytes = await _aes.decrypt(
            _box(wrapped, cipherLength: 32),
            secretKey: kek,
            aad: _aad('dek:PBKDF2-SHA-256:$_iterations'),
          );
          dek = SecretKeyData(bytes.toList(), overwriteWhenDestroyed: true);
          final snapshot = await _decrypt(
            _snapshot(await _snapshots.read(_name)),
            dek,
          );
          final backupKey = '$_key.legacy-preserved.v1';
          final previous = await _secure.read(backupKey);
          if (previous == null) {
            await _secure.write(backupKey, jsonEncode(record));
          } else if (previous != jsonEncode(record)) {
            throw const VaultCorrupted();
          }
          final encodedKey = _encode(bytes);
          await _secure.write(
            _key,
            jsonEncode({'v': 2, 'key': encodedKey, 'pending': false}),
          );
          _shared.dek = dek;
          _shared.wrappedIdentity = await _hash(encodedKey);
          dek = null;
          return snapshot;
        } finally {
          _eraseProviderBuffer(bytes);
          dek?.destroy();
          kek.destroy();
        }
      });

  /// Retained only for reading/testing the old experimental format.
  Future<void> create(String pin, Map<String, dynamic> initial) =>
      _serial(() async {
        _validatePin(pin);
        if (await _readRecord() != null) throw const VaultAlreadyExists();
        await _create(pin, initial);
      });

  /// Caller must first authenticate online and obtain a fresh synced snapshot.
  /// This is intentionally separate from create/unlock and never auto-recovers.
  /// Never replace retained data with a fabricated empty recovery snapshot.
  Future<void> recreateAfterSignIn(
    String pin,
    Map<String, dynamic> initial,
  ) async => throw const VaultLegacyFormat();

  Future<void> _create(String pin, Map<String, dynamic> initial) async {
    _shared.clear();
    final plain = utf8.encode(jsonEncode(initial));
    final dek = SecretKeyData(_randomBytes(32), overwriteWhenDestroyed: true);
    final salt = _randomBytes(16);
    SecretKey? kek;
    try {
      kek = await _derive(pin, salt);
      final wrapped = await _aes.encrypt(
        await dek.extractBytes(),
        secretKey: kek,
        nonce: _randomBytes(12),
        aad: _aad('dek:PBKDF2-SHA-256:$_iterations'),
      );
      final record = <String, dynamic>{
        'v': 1,
        'failures': 0,
        'blockedUntil': 0,
        'wrapped': {
          'v': 1,
          'kdf': 'PBKDF2-SHA-256',
          'iterations': _iterations,
          'salt': _encode(salt),
          ..._boxJson(wrapped),
        },
      };
      // A crash between these writes leaves an orphan or destroyed record,
      // which fails closed. It never turns into an automatically created vault.
      await _snapshots.writeAtomically(_name, await _seal(plain, dek, 1));
      await _secure.write(_key, jsonEncode(record));
      _shared.dek = dek;
      _shared.wrappedIdentity = jsonEncode(record['wrapped']);
    } catch (_) {
      dek.destroy();
      rethrow;
    } finally {
      kek?.destroy();
      plain.fillRange(0, plain.length, 0);
    }
  }

  /// Non-destructive legacy fixture reader. Old retry/wipe fields are metadata
  /// only: no new app PIN policy or destructive attempt counter is enforced.
  @visibleForTesting
  Future<Map<String, dynamic>> unlock(String pin) => _serial(() async {
    _shared.clear();
    _validatePin(pin);
    final record = await _readRecord();
    if (record == null) throw const VaultNotFound();
    if (record['v'] != 1) throw const VaultLegacyFormat();
    if (record['wrapped'] is! Map<String, dynamic>) {
      throw const VaultDestroyed();
    }
    final wrapped = record['wrapped'] as Map<String, dynamic>;
    final kek = await _derive(pin, _decode(wrapped['salt'], 16));
    SecretKeyData? dek;
    List<int>? bytes;
    try {
      try {
        bytes = await _aes.decrypt(
          _box(wrapped, cipherLength: 32),
          secretKey: kek,
          aad: _aad('dek:PBKDF2-SHA-256:$_iterations'),
        );
      } on SecretBoxAuthenticationError {
        throw const VaultWrongPin(0, Duration.zero);
      }
      dek = SecretKeyData(bytes.toList(), overwriteWhenDestroyed: true);
      final snapshot = await _decrypt(
        _snapshot(await _snapshots.read(_name)),
        dek,
      );
      _shared.dek = dek;
      _shared.wrappedIdentity = jsonEncode(wrapped);
      dek = null;
      return snapshot;
    } finally {
      _eraseProviderBuffer(bytes);
      dek?.destroy();
      kek.destroy();
    }
  });

  Future<void> save(Map<String, dynamic> snapshot) => _write(() async {
    await _requiredRecord();
    final dek = _shared.dek;
    if (dek == null) throw const VaultLocked();
    final old = _snapshot(await _snapshots.read(_name));
    // Authenticate existing data before replacing it; never heal tampering.
    await _decrypt(old, dek);
    final count = old['count'] as int;
    if (count >= 0x100000000) throw const VaultCorrupted();
    final plain = utf8.encode(jsonEncode(snapshot));
    try {
      await _snapshots.writeAtomically(
        _name,
        await _seal(plain, dek, count + 1),
      );
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  });

  /// Read an already-open device snapshot without unlocking or changing it.
  /// Background consumers must not reopen keys after explicit sign-out/lock.
  Future<Map<String, dynamic>> readDevice() => _serial(() async {
    final record = await _requiredRecord();
    if (record['v'] != 2) throw const VaultLegacyFormat();
    final dek = _shared.dek;
    if (dek == null) throw const VaultLocked();
    return _decrypt(_snapshot(await _snapshots.read(_name)), dek);
  });

  /// Atomically read, authenticate, transform and replace a device snapshot.
  /// The synchronous transform must not re-enter this vault. All handles in
  /// this app isolate share the same queue, including key clearing on lock.
  Future<void> updateDevice(
    Map<String, dynamic> Function(Map<String, dynamic> current) transform,
  ) => _write(() async {
    final record = await _requiredRecord();
    if (record['v'] != 2) throw const VaultLegacyFormat();
    final dek = _shared.dek;
    if (dek == null) throw const VaultLocked();
    final old = _snapshot(await _snapshots.read(_name));
    final current = await _decrypt(old, dek);
    final count = old['count'] as int;
    if (count >= 0x100000000) throw const VaultCorrupted();
    final next = transform(current);
    final plain = utf8.encode(jsonEncode(next));
    try {
      await _snapshots.writeAtomically(
        _name,
        await _seal(plain, dek, count + 1),
      );
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  });

  Future<void> lock() => _serial(() async => _shared.clear());

  Future<SecretKey> _derive(String pin, List<int> salt) async {
    final password = SecretKeyData(
      utf8.encode(pin),
      overwriteWhenDestroyed: true,
    );
    try {
      final derived = await Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: _iterations,
        bits: 256,
      ).deriveKey(secretKey: password, nonce: salt);
      try {
        return SecretKeyData(
          (await derived.extractBytes()).toList(),
          overwriteWhenDestroyed: true,
        );
      } finally {
        derived.destroy();
      }
    } finally {
      password.destroy();
    }
  }

  Future<String> _seal(List<int> plain, SecretKey key, int count) async {
    final box = await _aes.encrypt(
      plain,
      secretKey: key,
      nonce: _randomBytes(12),
      aad: _aad('snapshot:$count'),
    );
    return jsonEncode({'v': 1, 'count': count, ..._boxJson(box)});
  }

  Future<Map<String, dynamic>> _decrypt(
    Map<String, dynamic> envelope,
    SecretKey key,
  ) async {
    List<int>? plain;
    try {
      plain = await _aes.decrypt(
        _box(envelope),
        secretKey: key,
        aad: _aad('snapshot:${envelope['count']}'),
      );
      final decoded = jsonDecode(utf8.decode(plain));
      if (decoded is! Map<String, dynamic>) throw const VaultCorrupted();
      return decoded;
    } on SecretBoxAuthenticationError {
      throw const VaultCorrupted();
    } on FormatException {
      throw const VaultCorrupted();
    } finally {
      _eraseProviderBuffer(plain);
    }
  }

  Future<Map<String, dynamic>?> _readRecord() async {
    final raw = await _secure.read(_key);
    if (raw == null) {
      if (await _snapshots.read(_name) != null) throw const VaultCorrupted();
      _shared.clear();
      return null;
    }
    final record = _json(raw);
    if (record['v'] == 2) {
      _decode(record['key'], 32);
      if (record['pending'] is! bool) throw const VaultCorrupted();
      if (_shared.dek != null &&
          _shared.wrappedIdentity != await _hash(record['key'] as String)) {
        throw const VaultCorrupted();
      }
      return record;
    }
    final failures = record['failures'];
    final deadline = record['blockedUntil'];
    if (record['v'] != 1 ||
        failures is! int ||
        failures < 0 ||
        failures > 10 ||
        deadline is! int ||
        deadline < 0 ||
        (failures == 0 && deadline != 0)) {
      throw const VaultCorrupted();
    }
    if (failures == 10) {
      // Legacy metadata is never modified just by reading it.
      _shared.clear();
      return record;
    }
    final wrapped = record['wrapped'];
    if (wrapped is! Map<String, dynamic> ||
        wrapped['v'] != 1 ||
        wrapped['kdf'] != 'PBKDF2-SHA-256' ||
        wrapped['iterations'] is! int ||
        wrapped['iterations'] != _iterations) {
      throw const VaultCorrupted();
    }
    _decode(wrapped['salt'], 16);
    _box(wrapped, cipherLength: 32);
    if (_shared.dek != null && _shared.wrappedIdentity != jsonEncode(wrapped)) {
      throw const VaultCorrupted();
    }
    return record;
  }

  Future<Map<String, dynamic>> _requiredRecord() async {
    final record = await _readRecord();
    if (record == null) throw const VaultNotFound();
    if (record['failures'] == 10) throw const VaultDestroyed();
    return record;
  }

  static Map<String, dynamic> _snapshot(String? raw) {
    if (raw == null) throw const VaultCorrupted();
    final envelope = _json(raw);
    final count = envelope['count'];
    if (envelope['v'] != 1 ||
        count is! int ||
        count < 1 ||
        count > 0x100000000) {
      throw const VaultCorrupted();
    }
    _box(envelope);
    return envelope;
  }

  static void _validatePin(String pin) {
    if (RegExp(r'^[0-9]{4,12}$').stringMatch(pin) != pin) {
      throw const VaultInvalidPin();
    }
  }
}

Map<String, dynamic> _json(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
  } on FormatException {
    throw const VaultCorrupted();
  }
  throw const VaultCorrupted();
}

String _encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

List<int> _decode(dynamic value, [int? length]) {
  if (value is! String || !RegExp(r'^[A-Za-z0-9_-]*$').hasMatch(value)) {
    throw const VaultCorrupted();
  }
  try {
    final bytes = base64Url.decode(base64Url.normalize(value));
    if (_encode(bytes) != value || (length != null && bytes.length != length)) {
      throw const VaultCorrupted();
    }
    return bytes;
  } on FormatException {
    throw const VaultCorrupted();
  }
}

SecretBox _box(Map<String, dynamic> record, {int? cipherLength}) => SecretBox(
  _decode(record['ciphertext'], cipherLength),
  nonce: _decode(record['nonce'], 12),
  mac: Mac(_decode(record['tag'], 16)),
);

Map<String, dynamic> _boxJson(SecretBox box) => {
  'nonce': _encode(box.nonce),
  'ciphertext': _encode(box.cipherText),
  'tag': _encode(box.mac.bytes),
};

List<int> _randomBytes(int count) {
  final random = Random.secure();
  return List<int>.generate(count, (_) => random.nextInt(256));
}

// Native providers can return borrowed, read-only plaintext/key buffers. Clear
// writable results best-effort; immutable provider memory cannot be overwritten
// by Dart. Owned SecretKeyData copies are still destroyed explicitly.
void _eraseProviderBuffer(List<int>? bytes) {
  if (bytes == null) return;
  try {
    bytes.fillRange(0, bytes.length, 0);
  } on UnsupportedError {
    // Do not turn successful authentication into a storage failure merely
    // because the provider owns an immutable result buffer.
  }
}
