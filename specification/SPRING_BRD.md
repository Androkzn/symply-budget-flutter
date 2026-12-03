# Symply Budget (Ionic + Spring Boot) — Business Requirements Document

Product authority is [the shared product baseline](PRODUCT_BASELINE.md). This backend implementation reference is corrected by the user’s 2026-12-03 clarification. Shared requirements and React Native behavior govern product flows.

| Field | Value |
|---|---|
| Document | BRD — slice "Core budgeting with zero-knowledge household sync" |
| Version | 0.1 (draft for owner review) |
| Date | 2026-11-30 |
| Owner | Andrei Tekhtelev |
| Parent product | Symply Budget — `documents/requirements/Buget v2/Symply_Budget_BRD_v2.0.md` (v2.0, canonical) |
| Clients | **Reference:** React Native app (`Androkzn/symply-budget`) · **This build:** Ionic 8 + Angular 21 + Capacitor 8 |
| Backend | **This build:** Java 21 + Spring Boot 3 (`api/`), replacing the Cloudflare control plane for this slice only |
| Technical counterpart | [TRD.md](TRD.md) · API contract [`contract/openapi.yaml`](../contract/openapi.yaml) |

---

## 1. Purpose

This build serves two goals:

1. **Product.** Deliver the core of Symply Budget on a second stack: day-to-day budgeting that works offline, plus household
   sync that the company **cannot read**.
2. **Demonstration.** Show a production-grade, finance-industry backend built with **Spring Boot**, and a cross-platform
   **Ionic/Angular** client, for teams that build regulated financial products. It must survive review by an
   engineer from a large financial institution. Security, auditability and correctness come before features.

The product rules of the parent BRD v2.0 apply unchanged. Most importantly: **the device is the system of record, and the
server stores identity, membership, device public keys, metadata and opaque ciphertext only** (parent BR-040, BR-042, BR-061).

## 2. Objectives and success measures

| ID | Objective | Measure |
|---|---|---|
| OBJ-1 | Budgeting is fast and works offline | Expense entry < 10 s; all slice flows pass in airplane mode |
| OBJ-2 | A household of 2+ adults shares one budget | A change on device A appears on device B in ≤ 60 s when both are online |
| OBJ-3 | Zero-knowledge server | Server database dump and logs contain no amounts, payees, notes or category names (automated test) |
| OBJ-4 | Finance-grade backend | Security test suite (authn, authz matrix, token reuse, rate limits, input bounds) passes in CI. OWASP ASVS L2 checklist complete for in-scope areas |
| OBJ-5 | Credible stack comparison | Same flows measured against the RN reference (see the Simply Coach comparison framework) |

## 3. Scope of this slice

### 3.1 In scope

| Area | Parent BR IDs | Slice IDs |
|---|---|---|
| Account sign-up / sign-in, refresh, sign-out, devices | BR-001 (deviation, §6), BR-004, BR-005 | SB-AUTH-* |
| Offline local access and native authentication policy | BR-002, BR-003, BR-007 | Shared SB-LOCK-1, SB-LOCK-2 |
| Household create, invite adult (link / short code / QR), roles Owner + Adult | BR-010, BR-011, BR-012, BR-017 | SB-HH-* |
| Accounts, categories, monthly budgets (envelopes), transactions (expense / income / transfer) | BR-020, BR-022, BR-023 (monthly only), BR-026, BR-027 | SB-BUD-* |
| Month dashboard: planned, spent, remaining, by category | Parent design notes | SB-DASH-* |
| E2EE household sync through the server mailbox, conflict-free merge, sync status | BR-040..BR-047 | SB-SYNC-* |
| Remove member / revoke device with re-key | BR-006, BR-014 | SB-HH-5, SB-SYNC-6 |
| Local export (CSV) and local wipe | BR-055 | SB-DATA-* |

### 3.2 Out of scope for this slice (parent scope kept)

Mortgages/loans and amortisation, recurring rules, split transactions, encrypted backup and recovery phrase, WebRTC
peer-to-peer (the mailbox alone carries sync here), AI import, reminders and push, Soft Transfer, widgets/watch,
multi-household switcher, ownership transfer. Each is a later phase, and none is designed out.

## 4. Personas

| Persona | Need in this slice |
|---|---|
| Primary budgeter (owner) | Sets categories and monthly budgets, invites partner, removes a device |
| Partner (adult member) | Adds spending quickly, sees the same numbers |
| Single member | Fully usable alone, no "incomplete" state |
| Reviewer (financial-industry engineer) | Can read the API, threat model and tests, and finds no plaintext data, no weak auth, no missing authorization |

## 5. Business requirements

Priority **M** must, **S** should.

### 5.1 Identity and access

| ID | Requirement | P |
|---|---|---|
| SB-AUTH-1 | A person creates an account with email and password and signs in. Passwords are never stored or logged in plaintext | M |
| SB-AUTH-2 | Sessions use short-lived access tokens and rotating refresh tokens. Re-using an old refresh token revokes the whole session family | M |
| SB-AUTH-3 | Each install registers as a **device** with its own public keys. A user can list their devices and revoke any of them from another device | M |
| SB-AUTH-4 | Sign-in, refresh and invite acceptance are rate-limited, and failures reveal nothing about whether an email exists | M |
| SB-AUTH-5 | Every security-relevant event (sign-in success/failure, token reuse, device add/revoke, invite issue/accept, member removal) is written to an append-only audit log without secrets | M |

### 5.2 Offline access and native authentication

The shared product baseline supplies the requirements below. Implementation details follow the React Native behavior reference.

| ID | Requirement |
|---|---|
| SB-LOCK-1 | After initial authentication, local data remains available offline and app lock follows biometric/passcode policy. |
| SB-LOCK-2 | Repeated failed unlock attempts enforce delay and destructive-key safeguards; demo sessions are never locked. |

An expired online session affects synchronization. Offline local access follows the shared native authentication policy.

### 5.3 Household

| ID | Requirement | P |
|---|---|---|
| SB-HH-1 | A signed-in user creates a household and becomes its Owner. A household of one is complete | M |
| SB-HH-2 | The Owner invites an adult by shareable link, QR code or 8-character short code. Invites are single-use and expire in 24 h | M |
| SB-HH-3 | The invitee's device joins only after an Owner device **approves** it. Approval delivers the household key to that device, encrypted for it alone | M |
| SB-HH-4 | Roles: Owner and Adult. Both see and edit all budget data. Only Owners invite, approve, and remove | M |
| SB-HH-5 | An Owner removes a member or revokes a device. The server stops delivering to it, the household key rotates, and the app says plainly that copies already on that device remain | M |

### 5.4 Budgeting

| ID | Requirement | P |
|---|---|---|
| SB-BUD-1 | Accounts (e.g. chequing, credit card, cash) with name, type and opening balance | M |
| SB-BUD-2 | Categories in groups (e.g. Housing → Rent). Each category has a budgeted amount per month | M |
| SB-BUD-3 | Record an expense or income: amount, date, account, category, optional payee and note | M |
| SB-BUD-4 | Transfer between accounts. A transfer is never counted as spending or income | M |
| SB-BUD-5 | Edit and delete transactions. Each record shows who created it and who last changed it | M |
| SB-BUD-6 | Money is exact: integer minor units in one household currency, no floating point, round half-even where division occurs | M |
| SB-BUD-7 | Months start on day 1 (configurable start day is a later phase) | M |

### 5.5 Dashboard

| ID | Requirement | P |
|---|---|---|
| SB-DASH-1 | The first screen shows the current month: budgeted, spent, remaining, income, and days left | M |
| SB-DASH-2 | Per-category progress, with over-budget clearly marked by text as well as colour | M |
| SB-DASH-3 | Recent transactions with filters by month, account and category | M |
| SB-DASH-4 | Every total explains its source: budgeted vs actual vs transfer | S |

### 5.6 Sync

| ID | Requirement | P |
|---|---|---|
| SB-SYNC-1 | All household data is stored encrypted on every enrolled device | M |
| SB-SYNC-2 | Changes travel end-to-end encrypted. The server sees only ciphertext, sizes and timestamps | M |
| SB-SYNC-3 | Devices do not need to be online at the same time (server mailbox) | M |
| SB-SYNC-4 | Concurrent edits converge to the same state on every device without user action in the common case | M |
| SB-SYNC-5 | The app shows last sync time, pending changes and offline state | M |
| SB-SYNC-6 | After revocation and re-key, a revoked device cannot decrypt new changes even if it obtains them | M |
| SB-SYNC-7 | A newly approved device receives the full history | M |

### 5.7 Data rights

| ID | Requirement | P |
|---|---|---|
| SB-DATA-1 | Export transactions to CSV locally | M |
| SB-DATA-2 | Wipe all local data on demand | M |
| SB-DATA-3 | Account deletion removes server-side identity, devices and mailbox data | S |

## 6. Deviations from the parent BRD (recorded, not hidden)

| Parent | This slice | Why | Path back |
|---|---|---|---|
| BR-001: Shared User / Apple / Google / passkeys, no passwords | Email + password (Argon2id) | Spring Security demonstration, no fleet dependency | WebAuthn (passkeys) via Spring Security in a later phase |
| Cloudflare Workers / D1 / DO / R2 control plane | Spring Boot + PostgreSQL | Demonstrate the Java stack | Same contract, so the backend could be swapped |
| WebRTC P2P + ZK mailbox | ZK mailbox only | Smaller slice. The mailbox already satisfies BR-046 | Add P2P as an optimisation |

## 7. Acceptance criteria

| ID | Criterion | Maps to |
|---|---|---|
| SB-AC-1 | Register, sign in, refresh, sign out. Re-using a rotated refresh token returns 401 and revokes the family | AUTH-1, 2 |
| SB-AC-2 | Sign in, go offline, restart, access local data under the configured native authentication policy, add an expense and observe updated totals | Shared AC-OFFLINE-01 |
| SB-AC-4 | Owner invites by link. Invitee signs up, requests to join. Owner approves. Invitee sees the full history | HH-2, HH-3, SYNC-7 |
| SB-AC-5 | Both devices offline, each adds 5 transactions and edits the same category budget. Back online, both converge to identical state | SYNC-3, SYNC-4 |
| SB-AC-6 | Owner revokes the partner's device. New changes are not delivered to it, and old ciphertext captured from the API cannot be decrypted with the new key epoch | HH-5, SYNC-6 |
| SB-AC-7 | Automated scan of the PostgreSQL dump and server logs after AC-4/5 finds no amount, payee, note or category name | OBJ-3, SYNC-2 |
| SB-AC-8 | Authorization matrix: a user from household A gets 403/404 on every household-B endpoint. An Adult gets 403 on owner-only actions | HH-4 |
| SB-AC-9 | A transfer of 100.00 changes both account balances and leaves month spending unchanged | BUD-4 |
| SB-AC-10 | Arithmetic: 1000 random transactions sum exactly (property test), with no floating-point drift | BUD-6 |

## 8. Risks and open questions

| Risk | Mitigation |
|---|---|
| Home-grown crypto protocol errors | Standard primitives only (WebCrypto: ECDH P-256, HKDF-SHA-256, AES-256-GCM, ECDSA P-256), documented threat model, test vectors, independent review before any real data (parent BR-066) |
| Web build stores the vault in IndexedDB | Encrypted at rest. Documented as weaker than Keychain-backed native storage |
| Maven Central not reachable from the current cloud workspace | Owner allow-lists `repo.maven.apache.org`, or builds on the Mac |

**Open questions:** (1) Household currency is fixed at creation (CAD default). Is multi-currency needed in this slice?
(2) Separate GitHub repository `symply-budget-ionic` (assumed) or a folder in `symply-budget`?
