import 'household_service.dart';

/// Where a failure surfaced; a few kinds read differently per action.
enum HouseholdAction {
  general,
  provision,
  invite,
  join,
  approve,
  switching,
  leave,
  remove,
}

/// Friendly, content-free text for a typed household failure. Never includes
/// codes, secrets, tokens or ledger content.
String householdFailureMessage(
  Object error, {
  HouseholdAction action = HouseholdAction.general,
}) {
  if (error is! HouseholdFailure) {
    return 'Something went wrong. Your budget on this device has not changed.';
  }
  return switch (error.kind) {
    HouseholdFailureKind.locked =>
      'Your budget is locked. Unlock it to continue.',
    HouseholdFailureKind.storage => 'Local storage is unavailable. Your budget on this device has not changed.',
    // SB-HH-2 / open decision (b): a lost accept response is surfaced, never
    // retried automatically; the invite may already be used.
    HouseholdFailureKind.unavailable when action == HouseholdAction.join =>
      'We could not confirm the invite was accepted. Check your connection. '
          'If the code no longer works, ask for a new invite.',
    // RN e112797 BudgetHouseholdEditScreen.tsx:385-388.
    HouseholdFailureKind.unavailable when action == HouseholdAction.leave =>
      'We could not reach your household just now. Nothing has been '
          'deleted. Try again when you are back online.',
    HouseholdFailureKind.unavailable =>
      'Symply could not be reached. Check your connection and try again.',
    HouseholdFailureKind.rotationPending =>
      'The member is removed, but the household keys have not finished '
          'changing. This finishes automatically when you are online, or tap '
          'Finish securing.',
    // RN e112797 BudgetHouseholdEditScreen.tsx:378-383. The contract has no
    // role change, so there is no "make someone else an owner" step to offer.
    HouseholdFailureKind.lastOwner =>
      'You are the only owner, so you cannot leave while others are in this '
          'household. Nothing has been deleted.',
    HouseholdFailureKind.unauthenticated => 'Sign in again to manage households. Your budget on this device is still available.',
    HouseholdFailureKind.throttled =>
      'Too many attempts. Wait a moment and try again.',
    HouseholdFailureKind.notOwner => 'Only the household owner can do this.',
    HouseholdFailureKind.notMember =>
      'This device is not a member of that household.',
    HouseholdFailureKind.alreadyBound =>
      'This budget is already shared in a household.',
    HouseholdFailureKind.setupPending =>
      'Household setup has not finished. Tap Finish setup.',
    HouseholdFailureKind.setupOutcomeUnknown =>
      'We could not confirm the household was created. Tap Finish setup to '
          'check. Nothing will be created twice.',
    HouseholdFailureKind.setupAmbiguous =>
      'More than one new household was found, so nothing was changed.',
    HouseholdFailureKind.noPendingSetup =>
      'There is no household setup to finish.',
    HouseholdFailureKind.inviteExpired =>
      'This invite has expired or was cancelled. Ask for a new one.',
    HouseholdFailureKind.inviteUsed =>
      'This invite has already been used. Ask for a new one.',
    HouseholdFailureKind.inviteInvalid =>
      'That code was not recognised. Check it and try again.',
    HouseholdFailureKind.joinPending =>
      'This device is already waiting to join a household.',
    HouseholdFailureKind.joinRequestNotFound =>
      'That request is no longer waiting.',
    HouseholdFailureKind.keysOutOfDate =>
      'This device has out-of-date household keys. Sync, then try again.',
    HouseholdFailureKind.keyDeliveryRejected =>
      'The household keys could not be verified, so nothing was installed.',
    HouseholdFailureKind.conflict =>
      'Something changed in the meantime. Refresh and try again.',
    HouseholdFailureKind.invalidInput => 'That request was not valid.',
    HouseholdFailureKind.invalidResponse || HouseholdFailureKind.unexpected =>
      'Something went wrong. Your budget on this device has not changed.',
  };
}

/// Normalises a typed invite entry. Returns `(code: ..)` for an 8-character
/// Crockford code (hyphens/spaces ignored, case-insensitive, I/L→1, O→0) or
/// `(secret: ..)` for a 22-character invite key, else null. Matches the wire
/// patterns in specification/openapi.yaml (`/invites/accept`).
({String? code, String? secret})? parseInviteEntry(String raw) {
  final trimmed = raw.trim();
  if (RegExp(r'^[A-Za-z0-9_-]{22}$').hasMatch(trimmed)) {
    return (code: null, secret: trimmed);
  }
  final compact = trimmed
      .replaceAll(RegExp(r'[\s-]'), '')
      .toUpperCase()
      .replaceAll(RegExp('[IL]'), '1')
      .replaceAll('O', '0');
  if (RegExp(r'^[0-9A-HJKMNP-TV-Z]{8}$').hasMatch(compact)) {
    return (code: compact, secret: null);
  }
  return null;
}

/// `ABCD2345` → `ABCD-2345` for reading aloud.
String formatInviteCode(String code) =>
    code.length == 8 ? '${code.substring(0, 4)}-${code.substring(4)}' : code;

String shortHouseholdId(String id) => id.substring(0, 8);
