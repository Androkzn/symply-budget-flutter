import 'dart:convert';

import 'package:flutter/services.dart';

import 'auth_transport.dart';

class NativeDeviceIdentity {
  const NativeDeviceIdentity([
    this._channel = const MethodChannel('symply_budget/device_identity'),
  ]);

  final MethodChannel _channel;

  Future<bool> isSupported() async {
    try {
      return await _channel.invokeMethod<bool>('isSupported') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<DeviceRegistration> forAccount(Uri baseUri, String email) async {
    try {
      final registration = await _channel.invokeMapMethod<String, Object?>(
        'loadOrCreate',
        {'backend': baseUri.toString(), 'email': email},
      );
      if (registration
          case {
            'name': final String name,
            'agreementPublicKey': final String agreement,
            'signingPublicKey': final String signing,
          }
          when name.isNotEmpty &&
              name.runes.length <= 60 &&
              agreement != signing &&
              _encodedKey.hasMatch(agreement) &&
              _encodedKey.hasMatch(signing)) {
        return DeviceRegistration(
          name: name,
          agreementPublicKey: agreement,
          signingPublicKey: signing,
        );
      }
      throw const AuthFailure(AuthFailureKind.deviceIdentity);
    } on PlatformException catch (failure) {
      throw AuthFailure(
        failure.code == 'unsupported'
            ? AuthFailureKind.notConfigured
            : AuthFailureKind.deviceIdentity,
      );
    } on MissingPluginException {
      throw const AuthFailure(AuthFailureKind.notConfigured);
    }
  }

  /// Signs the message with ECDSA P-256/SHA-256 (one hash), returning r || s.
  /// The limit allows a 64 KiB sealed op plus its authenticated metadata.
  Future<List<int>> sign(Uri baseUri, String email, List<int> message) async {
    if (message.length > 128 * 1024 ||
        message.any((byte) => byte < 0 || byte > 255)) {
      throw const AuthFailure(AuthFailureKind.deviceIdentity);
    }
    return _operate(baseUri, email, 'sign', 'message', _encode(message), 64);
  }

  /// Returns the raw 32-byte ECDH secret. Private keys stay in native storage.
  Future<List<int>> agree(
    Uri baseUri,
    String email,
    String peerPublicKey,
  ) async {
    final peer = _decode(peerPublicKey, 91);
    if (peer == null ||
        !_spkiPrefix.asMap().entries.every(
          (entry) => peer[entry.key] == entry.value,
        )) {
      throw const AuthFailure(AuthFailureKind.deviceIdentity);
    }
    return _operate(
      baseUri,
      email,
      'agree',
      'peerPublicKey',
      peerPublicKey,
      32,
    );
  }

  /// Verifies raw IEEE P1363 ECDSA P-256/SHA-256 without an account or key lookup.
  Future<bool> verify({
    required String publicKey,
    required List<int> message,
    required List<int> signature,
  }) async {
    final publicBytes = _decode(publicKey, 91);
    if (publicBytes == null ||
        !_spkiPrefix.asMap().entries.every(
          (entry) => publicBytes[entry.key] == entry.value,
        ) ||
        message.length > 128 * 1024 ||
        message.any((byte) => byte < 0 || byte > 255) ||
        signature.length != 64 ||
        signature.any((byte) => byte < 0 || byte > 255)) {
      throw const AuthFailure(AuthFailureKind.deviceIdentity);
    }
    try {
      final response = await _channel.invokeMethod<Object?>('verify', {
        'publicKey': publicKey,
        'message': _encode(message),
        'signature': _encode(signature),
      });
      if (response is! bool) {
        throw const AuthFailure(AuthFailureKind.deviceIdentity);
      }
      return response;
    } on PlatformException catch (failure) {
      throw AuthFailure(
        failure.code == 'unsupported'
            ? AuthFailureKind.notConfigured
            : AuthFailureKind.deviceIdentity,
      );
    } on MissingPluginException {
      throw const AuthFailure(AuthFailureKind.notConfigured);
    }
  }

  Future<List<int>> _operate(
    Uri baseUri,
    String email,
    String method,
    String argument,
    String value,
    int length,
  ) async {
    if (baseUri.toString().trim().isEmpty ||
        email.trim().isEmpty ||
        baseUri.toString().contains('\u0000') ||
        email.contains('\u0000')) {
      throw const AuthFailure(AuthFailureKind.deviceIdentity);
    }
    try {
      final response = await _channel.invokeMethod<Object?>(method, {
        'backend': baseUri.toString(),
        'email': email,
        argument: value,
      });
      final bytes = response is String ? _decode(response, length) : null;
      if (bytes == null) {
        throw const AuthFailure(AuthFailureKind.deviceIdentity);
      }
      return List<int>.unmodifiable(bytes);
    } on PlatformException catch (failure) {
      throw AuthFailure(
        failure.code == 'unsupported'
            ? AuthFailureKind.notConfigured
            : AuthFailureKind.deviceIdentity,
      );
    } on MissingPluginException {
      throw const AuthFailure(AuthFailureKind.notConfigured);
    }
  }

  static String _encode(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  static List<int>? _decode(String value, int length) {
    if (value.length != (length * 8 + 5) ~/ 6 ||
        !RegExp(r'^[A-Za-z0-9_-]*$').hasMatch(value)) {
      return null;
    }
    try {
      final bytes = base64Url.decode(base64Url.normalize(value));
      return bytes.length == length && _encode(bytes) == value ? bytes : null;
    } on FormatException {
      return null;
    }
  }

  static const _spkiPrefix = <int>[
    0x30,
    0x59,
    0x30,
    0x13,
    0x06,
    0x07,
    0x2a,
    0x86,
    0x48,
    0xce,
    0x3d,
    0x02,
    0x01,
    0x06,
    0x08,
    0x2a,
    0x86,
    0x48,
    0xce,
    0x3d,
    0x03,
    0x01,
    0x07,
    0x03,
    0x42,
    0x00,
    0x04,
  ];

  static final _encodedKey = RegExp(r'^[A-Za-z0-9_-]{122}$');
}
