# Symply Budget (Ionic + Spring Boot) — Technical Requirements Document

Product authority is [the shared product baseline](PRODUCT_BASELINE.md). This document supplies backend and cryptographic implementation details. Native access follows the shared React Native policy and the user’s 2026-12-03 clarification.

| Field | Value |
|---|---|
| Document | TRD for the slice defined in [BRD.md](BRD.md) |
| Version | 0.1 (draft) |
| Date | 2026-11-30 |
| Contract | [`contract/openapi.yaml`](../contract/openapi.yaml) is normative for every HTTP detail |
| Method | Requirements → contract → tests → implementation → verification against requirements |

---

## 1. Repository layout

```text
symply-budget-ionic/
├── docs/                 BRD, TRD, threat model, ADRs, acceptance matrix
├── contract/openapi.yaml HTTP contract (source of truth for client and server)
├── app/                  Ionic 8 + Angular 21 + Capacitor 8 client
│   └── src/app/
│       ├── domain/       PURE TypeScript: money, entities, op log, merge, projections (no Angular imports)
│       ├── crypto/       PURE TypeScript on WebCrypto: keys, envelopes, op sealing, vault key derivation
│       ├── core/         Angular services: api client, auth, vault storage, sync engine, repositories
│       ├── pages/        Screens
│       └── shared/       UI components
└── api/                  Java 21 + Spring Boot 3 service (Gradle Kotlin DSL)
```

**TR-LAYER-1.** `domain/` and `crypto/` import nothing from Angular, Ionic or Capacitor. They run under Vitest in Node
(WebCrypto is available as `globalThis.crypto.subtle` in Node ≥ 20).
**TR-LAYER-2.** Pages never call `fetch` and never touch storage directly. They use `core/` services.

## 2. System architecture

```text
 Device A (Ionic)                                   Device B (Ionic)
 ┌──────────────────────────┐                       ┌──────────────────────────┐
 │ UI ─ repositories        │                       │                          │
 │      │                   │                       │                          │
 │ domain: ops → merge →    │                       │  same                    │
 │         projections      │                       │                          │
 │ vault: IndexedDB,        │   ciphertext only     │                          │
 │   AES-GCM at rest        │ ───────────────┐      │                          │
 │ crypto: HDK seals ops    │                ▼      │                          │
 └──────────────────────────┘   ┌──────────────────────────┐  ◄────────────────┘
                                │ Spring Boot API          │
                                │ auth · households ·      │
                                │ devices · key envelopes ·│
                                │ op mailbox · audit       │
                                └────────────┬─────────────┘
                                             │
                                        PostgreSQL 16
```

The server never holds a key that can decrypt household data. It is an authenticated, authorised, rate-limited relay
and directory.

## 3. Domain model (client, `app/src/app/domain`)

### 3.1 Money

- **TR-MONEY-1.** `Money = { minor: bigint-safe integer, currency: 'CAD' | 'USD' | … }`. Stored as integer minor units
  (`number` restricted to safe integers; throw on overflow beyond `Number.MAX_SAFE_INTEGER`).
- **TR-MONEY-2.** No floating-point arithmetic on amounts. Parsing `"12.345"` with a 2-decimal currency is rejected.
  Display uses `Intl.NumberFormat`.
- **TR-MONEY-3.** Any division (e.g. daily allowance) rounds half-even and is display-only. It is never stored.

### 3.2 Entities

All IDs are UUIDv4 generated on the device. Every entity has `createdAt`, `createdBy` (memberId), `updatedAt`,
`updatedBy`, and `deleted` (tombstone).

| Entity | Fields |
|---|---|
| `Account` | `id, name, type ('chequing'|'savings'|'credit'|'cash'), openingBalance: Money, archived` |
| `CategoryGroup` | `id, name, order` |
| `Category` | `id, groupId, name, order, archived` |
| `MonthBudget` | `id = categoryId + ':' + 'YYYY-MM'`, `categoryId, month, amount: Money` |
| `Transaction` | `id, kind ('expense'|'income'|'transfer'), amount: Money (> 0), date 'YYYY-MM-DD', accountId, toAccountId? (transfer only), categoryId? (required for expense/income), payee?, note?` |
| `HouseholdSettings` | `id='settings', name, currency, monthStartDay=1` |

**TR-DOM-1.** Validation lives in the domain (pure functions returning typed errors). UI and sync both call it.

### 3.3 Operation log and merge

Every local change produces an **op**:

```ts
interface Op {
  opId: string;          // UUIDv4, idempotency key end to end
  hlc: string;           // hybrid logical clock "<wallMs 13 digits>-<counter 4 digits>-<deviceId>", lexicographically ordered
  deviceId: string;
  memberId: string;
  entity: 'account'|'categoryGroup'|'category'|'monthBudget'|'transaction'|'settings';
  entityId: string;
  action: 'upsert'|'delete';
  fields?: Record<string, unknown>;   // changed fields only (upsert)
}
```

- **TR-OP-1.** State = fold of all ops. Merge is **per-field last-writer-wins by HLC**, and `delete` is a tombstone that
  wins over any upsert with a lower HLC. Applying the same set of ops in any order yields identical state
  (commutative, idempotent). Property tests prove this.
- **TR-OP-2.** HLC: `send/local` and `receive` rules per Kulkarni et al. A remote HLC more than 5 minutes ahead of local
  wall time is accepted but not adopted into the local clock (clock-skew guard).
- **TR-OP-3.** Projections (balances, month summaries) are recomputed from state, never stored as truth.

### 3.4 Projections

- `accountBalance(accountId)` = opening + income − expense ± transfers.
- `monthSummary(month)` → per category `{budgeted, spent, remaining, overBudget}`, totals `{budgeted, spent, income, remaining}`.
  Transfers are excluded from spent and income (BRD SB-BUD-4).

## 4. Cryptography (client, `app/src/app/crypto`)

Primitives come only from WebCrypto. No custom primitives.

| Purpose | Algorithm |
|---|---|
| Device agreement key | ECDH P-256 (non-extractable private key where the platform allows) |
| Device signing key | ECDSA P-256 / SHA-256 |
| Household Data Key (HDK) | AES-256-GCM, random, versioned by `keyEpoch` |
| HDK wrap for a device | ECDH(sender priv, recipient pub) → HKDF-SHA-256 (salt = 32 random bytes, info = `"sb:hdk-wrap:v1:" + householdId + ":" + epoch + ":" + recipientDeviceId`) → AES-256-GCM |
| Op sealing | AES-256-GCM with HDK[epoch]. 96-bit random nonce. AAD = `"sb:op:v1:" + householdId + ":" + epoch + ":" + opId` |
| Op authenticity | ECDSA signature over `SHA-256(AAD ‖ nonce ‖ ciphertext)` by the author device. Receivers verify against the device directory before decrypting |
| Vault key (local at rest) | Random AES-256-GCM data key (DEK), protected by platform secure storage under the shared native authentication policy |

- **TR-CRYPTO-1.** Nonces are never reused: random 96-bit per message. A key is rotated after at most 2^32 messages
  (unreachable in practice, but asserted).
- **TR-CRYPTO-2.** Signature or tag failure → the op is quarantined and reported. It is never applied.
- **TR-CRYPTO-3.** Revocation → the Owner device generates `epoch+1`, wraps it for the remaining active devices only, and
  seals all new ops with the new epoch. Old epochs stay available locally to read history.
- **TR-CRYPTO-4.** Test vectors: round-trip, tamper (each byte of AAD, nonce, ciphertext and signature), and wrong-epoch tests.
- **TR-CRYPTO-5.** Encoding on the wire: base64url without padding.

## 5. Local storage (client)

- **TR-VAULT-1.** IndexedDB database `sb-vault`. Stores `ops` (sealed with the DEK), `meta` (non-sensitive: device ID,
  HLC, sync cursor), and `keys` (platform-protected DEK, device private keys as non-extractable `CryptoKey` objects
  where supported, otherwise wrapped by the DEK).
- **TR-VAULT-2.** Locked state: no plaintext financial data in memory. Unlock decrypts into an in-memory state.
- **TR-VAULT-4.** Native builds may switch the backend of the same interface to `@capacitor-community/sqlite` with
  SQLCipher. The interface is `VaultStore { get, put, delete, list(prefix) }`.

## 6. Sync engine (client)

- **TR-SYNC-1.** Outbox: every local op is persisted before the UI shows it as saved.
- **TR-SYNC-2.** Push: batches of ≤ 100 sealed ops to `POST /households/{id}/ops` with `opId` idempotency. The server assigns a
  monotonically increasing `seq` per household.
- **TR-SYNC-3.** Pull: `GET /households/{id}/ops?after={cursor}&limit=500` until `hasMore=false`. Verify, decrypt, merge, then
  advance the cursor (persisted).
- **TR-SYNC-4.** Triggers: app foreground, local change (debounced 2 s), network regained, and every 30 s while
  foregrounded. Exponential backoff with jitter on failure.
- **TR-SYNC-5.** Status surface: `idle | syncing | offline | error | locked`, `lastSyncedAt`, `pendingCount`.

## 7. Backend (Spring Boot, `api/`)

### 7.1 Stack

Java 21, Spring Boot 3.4.x, Gradle Kotlin DSL, Spring Web, Spring Security (OAuth2 Resource Server for JWT),
Spring Data JPA, PostgreSQL 16, Flyway, Bean Validation, springdoc-openapi, Actuator + Micrometer, Testcontainers +
JUnit 5 + AssertJ + REST Assured. Packaged as an OCI image (Jib or Dockerfile), with Kubernetes manifests (`api/deploy/k8s`).

### 7.2 Package structure (hexagonal, by feature)

```text
com.symply.budget.api
├── auth/        controller, service, token issuing, refresh rotation, password hashing
├── device/      device registry
├── household/   households, membership, invites, approvals
├── keys/        key envelopes (opaque)
├── mailbox/     op mailbox (opaque)
├── audit/       append-only audit events
├── common/      error model (RFC 9457 problem+json), rate limiting, request IDs, clock
└── config/      security, Jackson, OpenAPI
```

### 7.3 Security requirements

| ID | Requirement |
|---|---|
| TR-SEC-1 | Passwords: Argon2id (Spring Security `Argon2PasswordEncoder`, m=19 MiB, t=2, p=1). Minimum 12 characters, checked against a breached-password list (top 100k bundled) |
| TR-SEC-2 | Access token: JWT, ES256, 10-minute TTL, claims `sub`, `sid` (session ID), `did` (device ID), `iat`, `exp`, `iss`, `aud`. Keys from configuration, rotation by `kid` |
| TR-SEC-3 | Refresh token: 256-bit random, stored as SHA-256 hash, 30-day sliding expiry, **rotated on every use**. Re-use of a rotated token revokes the whole session family and is audited |
| TR-SEC-4 | Authorization is enforced in the service layer on every call: membership check by `(householdId, userId)` and role check for owner actions. Unknown or foreign households return **404** (no existence leak) |
| TR-SEC-5 | Rate limits (Bucket4j, per IP + per account): login 5/min, register 3/min, refresh 30/min, invite accept 10/hour |
| TR-SEC-6 | Uniform login failure message and constant-time comparison. Dummy Argon2 hash on unknown email to equalise timing |
| TR-SEC-7 | Input bounds: ciphertext ≤ 64 KiB per op, ≤ 100 ops per batch, request body ≤ 2 MiB, string fields length-limited in the contract |
| TR-SEC-8 | Headers: HSTS, `X-Content-Type-Options`, `Referrer-Policy: no-referrer`, strict CORS allow-list, `Cache-Control: no-store` on auth responses |
| TR-SEC-9 | Logs: structured JSON, request ID, no tokens, passwords, invite secrets, ciphertext or emails (hashed if needed) |
| TR-SEC-10 | Invites: 128-bit secret in the link, 8-character Crockford base32 short code, both stored only as SHA-256. Single use, 24 h expiry, revocable |
| TR-SEC-11 | Audit events are append-only (no UPDATE/DELETE grants on the table for the app role) |

### 7.4 Data model (PostgreSQL, Flyway `V1__init.sql`)

| Table | Key columns |
|---|---|
| `app_user` | `id uuid pk, email citext unique, password_hash, created_at, deleted_at` |
| `device` | `id uuid pk, user_id fk, name, agreement_public_key (SPKI base64url), signing_public_key, created_at, last_seen_at, revoked_at` |
| `session` | `id uuid pk, user_id, device_id, family_id, refresh_hash unique, expires_at, rotated_at, revoked_at` |
| `household` | `id uuid pk, created_by, created_at, current_key_epoch int` |
| `membership` | `household_id, user_id, role ('OWNER'|'ADULT'), status ('ACTIVE'|'REMOVED'), joined_at, removed_at, pk(household_id,user_id)` |
| `invite` | `id, household_id, created_by, secret_hash unique, code_hash unique, expires_at, accepted_by, accepted_at, revoked_at` |
| `join_request` | `id, household_id, user_id, device_id, invite_id, status ('PENDING'|'APPROVED'|'REJECTED'), created_at, decided_by, decided_at` |
| `key_envelope` | `id, household_id, key_epoch, recipient_device_id, sender_device_id, payload bytea (opaque), created_at` |
| `op_message` | `household_id, seq bigint, op_id uuid, key_epoch, author_device_id, payload bytea (opaque), created_at; pk(household_id, seq); unique(household_id, op_id)` |
| `audit_event` | `id bigserial, occurred_at, actor_user_id, actor_device_id, household_id, type, ip_hash, details jsonb (no secrets)` |

- **TR-DB-1.** `seq` is assigned in a transaction with `SELECT … FOR UPDATE` on a per-household counter row
  (`household.next_seq`), so ordering is gap-free and consistent.
- **TR-DB-2.** **No column holds plaintext financial data.** The only household payloads are `bytea` ciphertext (BRD OBJ-3).

### 7.5 Error model

RFC 9457 `application/problem+json` with `type`, `title`, `status`, `detail`, `instance`, and a stable `code`
(e.g. `auth.invalid_credentials`, `household.not_found`, `invite.expired`, `mailbox.too_large`).

## 8. Client ↔ server flows

**Sign-up → first device**
1. `POST /auth/register` → account.
2. The device generates agreement and signing key pairs and calls `POST /auth/login` with the device's public keys → tokens + `deviceId`.
3. `POST /households` → household. The device creates HDK epoch 1, wraps it for itself, and calls `POST /households/{id}/key-envelopes`.

**Invite partner**
1. Owner: `POST /households/{id}/invites` → `{inviteId, link, code, expiresAt}` (the secret is shown once).
2. Partner (signed in, device registered): `POST /invites/accept {secret|code}` → `join_request` PENDING.
3. Owner device: `GET /households/{id}/join-requests` → shows the requester's device key fingerprint for OOB comparison →
   `POST …/join-requests/{rid}/approve` with a key envelope for each epoch, wrapped for the new device.
4. Partner device: `GET /households` and `GET /households/{id}/key-envelopes?deviceId=me` → unwraps HDKs → pulls ops from seq 0.

**Revoke**
Owner: `DELETE /households/{id}/members/{userId}` or `POST /devices/{id}/revoke` → server sets revoked → Owner device
rotates epoch, uploads envelopes for the remaining devices → `PATCH /households/{id} {currentKeyEpoch}`.
After rotation the server rejects new ops whose `keyEpoch` is lower than `household.current_key_epoch` (`409 mailbox.stale_epoch`), so a device that missed the rotation re-fetches envelopes before pushing.

## 9. Testing (spec-driven)

| Layer | Tooling | Required suites |
|---|---|---|
| Domain | Vitest | money arithmetic + parsing, validation, HLC, merge properties (order-independence, idempotency, tombstones, concurrent field edits), projections (transfers excluded, over-budget) |
| Crypto | Vitest (Node WebCrypto) | key gen/export/import, wrap/unwrap, seal/open, signature verify, tamper matrix, wrong-epoch, platform-protected local key access |
| Client services | Vitest + fake IndexedDB | outbox persistence, sync loop against a fake API, offline restart and configured native authentication |
| API unit | JUnit 5 | token service, refresh rotation and reuse detection, invite code/secret hashing, authorization policy |
| API integration | Testcontainers PostgreSQL + REST Assured | every endpoint in the contract. Authorization matrix (BRD SB-AC-8). Rate limits. Problem+json shape |
| Contract | openapi.yaml validated in both builds | Client wire types generated from the contract. API responses validated against the schema in integration tests |
| E2E | Playwright (web build) + 2 browser contexts | BRD SB-AC-2, 4, 5, 6 |
| Zero-knowledge | Script over `pg_dump` + logs | BRD SB-AC-7 |

Each BRD acceptance row maps to test IDs in `docs/ACCEPTANCE-MATRIX.md`.

## 10. Delivery

- Local: `docker compose up` (PostgreSQL + API), `npm start` in `app/`.
- CI: build, all tests, OpenAPI lint, dependency audit (OWASP dependency-check / npm audit), container image scan.
- Deploy: container image → Kubernetes (kind locally. EKS or ECS Fargate for a time-boxed demo), managed PostgreSQL (RDS).
  Secrets come from the environment / AWS Secrets Manager, never from the repository.
