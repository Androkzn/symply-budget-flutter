# Authentication and session contract

The Flutter auth slice follows the reference API but does not copy its implementation. The navigation boundary is a state machine, not a boolean `isLoggedIn`.

## Required lifecycle

```text
Splash → restore secure session → Login/Register
      → authenticated session → onboarding (new account) → Home
```

`signedIn` is valid only after secure-token hydration and opening the account-scoped local vault. A session-expiry or revoke response clears the session and returns to signed-out state. Logout changes the UI state first; best-effort server revoke and local cleanup follow.

## API surface

- `POST /auth/login`
- `POST /auth/register`
- `POST /auth/logout`
- `POST /auth/refresh`
- `POST /auth/forgot-password`
- `POST /auth/reset-password`
- `POST /auth/change-password`
- `POST /auth/verify-email`
- `POST /auth/resend-verification`
- `POST /auth/accept-terms`

The Flutter adapter must map `application/problem+json` stable codes to safe user-facing sentences. It must not expose raw server messages, distinguish unknown email from wrong password, or log credentials/tokens.

## Secure boundary

```text
AuthRepository → SecureTokenStore → runtime AuthState
```

Access/refresh tokens and expiry belong in platform secure storage only. They do not belong in shared preferences, ordinary SQLite, navigation state, analytics or crash logs. Refresh is rotated and guarded by a single in-process lock. Logout removes tokens and account-scoped local state.

The current `DemoAuthRepository` exists only to make the UI vertical slice testable. It is not evidence of production authentication and must be replaced before the auth gate is marked complete.

## UI acceptance

- booting shows splash, never a login flicker;
- signed-out shows login with safe inline errors;
- submit disables duplicate attempts;
- password is never persisted or displayed in logs;
- valid secure session restores without login;
- expired/revoked session returns to login;
- new accounts route through terms/onboarding before Home;
- logout immediately removes authenticated screens.
