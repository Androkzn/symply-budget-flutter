/// Registration is deliberately separate from AuthTransport for compatibility.
/// A missing/unusable response may hide a committed account creation.
enum RegistrationFailureKind { invalidInput, rejected, throttled, unknown }

class RegistrationFailure implements Exception {
  const RegistrationFailure(this.kind);
  final RegistrationFailureKind kind;
}

String? validateRegistration({
  required String displayName,
  required String email,
  required String password,
  required String confirmation,
}) {
  final name = displayName.trim();
  final address = email.trim();
  if (name.isEmpty ||
      address.isEmpty ||
      password.isEmpty ||
      confirmation.isEmpty) {
    return 'Please fill in all fields';
  }
  if (address.length > 254 ||
      !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(address)) {
    return 'Enter a valid email address';
  }
  if (password != confirmation) return 'Passwords do not match';
  if (name.length > 80) return 'Name must be at most 80 characters';
  if (password.runes.length < 12) {
    return 'Password must be at least 12 characters';
  }
  if (password.runes.length > 128) {
    return 'Password must be at most 128 characters';
  }
  final lower = password.toLowerCase();
  final mail = address.toLowerCase();
  if (lower == mail || lower == mail.split('@').first) {
    return 'Password must not be your email';
  }
  return null;
}
