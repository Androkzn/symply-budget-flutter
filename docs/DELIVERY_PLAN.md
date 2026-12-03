# Flutter delivery plan

## Active delivery outcome

Complete the Flutter implementation against all 37 requirements and 29 acceptance cases in `specification/PRODUCT_BASELINE.md`, with functional and UI parity and evidence at each required layer. Continue from one ready slice to the next during the authorized build. Progress updates and durable checkpoints accompany that work. Completion requires the full requested outcome, including applicable native and integration gates.

Current parallel work covers registration, offline operation-log projections, platform-protected encrypted persistence, and mortgage calculations. The integrating agent owns startup, local unlock, UI integration, and combined evidence. Verified milestones and open cases stay in `ACCEPTANCE_MATRIX.md`.

## Phase 0 — baseline and contracts

- create Flutter workspace and CI
- copy/normalize the 37 requirements, 29 acceptance cases and API schemas
- define domain entities, error model and versioned local schema
- establish golden/reference capture process

## Phase 1 — offline financial core

- encrypted local database and migrations
- account, budget, spending, transfers, savings and category rules
- deterministic operations, idempotency and conflict resolution
- restart/offline tests before screens depend on the state

## Phase 2 — API and sync

- typed client generated from OpenAPI
- auth/session/device enrollment
- sealed signed operations and mailbox sync
- two-client convergence and unreadable-server-data tests

## Phase 3 — UI parity

- navigation shell and responsive layouts
- reproduce the reference screens from the contract and captured states
- accessibility, loading/error/empty states and destructive-action confirmations

## Phase 4 — native integrations and release

- secure storage, background refresh, push, camera/document import
- Widget, Watch and provider sandbox journeys
- signed iOS/Android acceptance evidence
- performance, crash and release gates

The target is to beat the previous ~20 elapsed-hour Ionic milestone by reducing rework through earlier contract, persistence and gate coverage—not by hiding native or sync work behind mocks.

## Next registration slice

The pinned Ionic baseline is `a6a83fb`, BRD `SB-AUTH-1` and `SB-AC-1`, OpenAPI `RegisterRequest` and `User`, and `app/src/app/features/auth/pages/register.page.ts`. The observable journey is Create Account → register → existing device-enrolling login → account setup.

- Reproduce Full Name, Email, Password, Confirm Password, password visibility, submit progress, inline errors, and return to Sign In from the reference screen.
- Extend the existing transport for `POST /v1/auth/register` with `email`, `password`, and `displayName`. Success is a 201 User response. Login follows registration to create the session and enroll the device.
- Reuse native key providers, the secure session record, the authenticated boundary, and the guarded sign-in controller. Account setup is the current Flutter success destination.
- Cover validation, duplicate submission, duplicate email, weak-password response, throttling, malformed responses, and network failure. Verify registration success followed by login failure so a retry does not repeat account creation.
- Check the UI journey against an isolated backend in addition to transport and controller checks. The live iOS authentication gate creates its account through the API as test setup.

Before closing registration parity, reconcile the reference's duplicate-email disclosure with BRD SB-AUTH-4, the password policy's Unicode length rules and breached-password coverage, and the reference's placeholder social-signup buttons. These remain visible acceptance questions for that slice.
