# Symply Budget product baseline

Version: 1.0  
Status: normative for React Native and Ionic implementations  
Rule: a feature is accepted only when its requirement and acceptance case have passing automated evidence in both implementations.

## Requirements

| ID | Requirement |
|---|---|
| SB-AUTH-1 | A member can register, sign in, refresh a session, sign out, and recover access without leaking account existence or credentials. |
| SB-AUTH-2 | Google and Apple sign-in validate issuer, audience, signature, expiry, and verified identity before creating or reusing an account. |
| SB-AUTH-3 | Every installation has a distinct device identity and cryptographic keys; members can list and revoke devices. |
| SB-LOCK-1 | After initial authentication, local data remains available offline and app lock follows biometric/passcode policy. |
| SB-LOCK-2 | Repeated failed unlock attempts enforce delay and destructive-key safeguards; demo sessions are never locked. |
| SB-HH-1 | A member can create, edit, switch, leave, and delete households subject to role rules. |
| SB-HH-2 | An owner can invite through a link, QR code, or short code; invites expire and cannot be reused. |
| SB-HH-3 | Joining requires owner approval and delivers household keys only to the approved device. |
| SB-HH-4 | Owner/adult authorization is enforced consistently by client and server. |
| SB-HH-5 | Member/device revocation stops future delivery and rotates the household key epoch. |
| SB-BUD-1 | Accounts, categories, monthly budgets, income, planned items, and spendings use exact integer minor units. |
| SB-BUD-2 | Members can create, edit, return, transfer, bulk-edit, and delete entries offline. |
| SB-BUD-3 | Transfers change account balances without changing spending or income totals. |
| SB-BUD-4 | Dates, month boundaries, ranges, currency, tax, discounts, tags, claims, and reimbursements remain deterministic. |
| SB-DASH-1 | Dashboard totals, category progress, encouragement, trends, and recent activity derive from the same ledger projection. |
| SB-PLAN-1 | Planning supports year setup, timeline, caps, sub-budgets, priorities, dates, ranges, filters, and summaries. |
| SB-SPEND-1 | Spending supports monthly/all views, filters, tags, claims, recurring items, bills, and bulk operations. |
| SB-SAVE-1 | Savings supports entries, goals, income, recurring payments, history, import, forecasting, and projection scenarios. |
| SB-PENSION-1 | Pension/registered accounts support members, contributions, goals, imports, backfill, and projections. |
| SB-MORTGAGE-1 | Mortgage calculations implement Canadian compounding, payment frequencies, reconciliation, renewal, scenarios, and Actual/365 variable interest. |
| SB-WISH-1 | Wishes support creation, links, estimates, ordering, collaboration, completion, and deletion. |
| SB-AI-1 | AI access supports provider consent/BYOK, model choice, key sharing, usage visibility, and entitlement enforcement. |
| SB-AI-2 | Receipt/document imports create reviewable drafts and never persist extracted changes before confirmation. |
| SB-BACKUP-1 | Local backup/export and restore round-trip all supported household data without silent loss. |
| SB-BACKUP-2 | Encrypted backups use a validated 12-word recovery phrase, versioned format, strong KDF, and fail closed on wrong input. |
| SB-BACKUP-3 | Optional Google Drive backup authenticates, uploads, lists, restores, and reports failures without losing local backups. |
| SB-SYNC-1 | Offline operations are encrypted, authenticated, ordered, idempotent, and converge after concurrent edits. |
| SB-SYNC-2 | The server stores only identity, membership, metadata, public keys, and opaque ciphertext. |
| SB-SYNC-3 | A newly approved device receives full history; revoked devices cannot decrypt new epochs. |
| SB-NATIVE-1 | Camera/photo selection, QR, clipboard, files, network state, and secure storage work through platform adapters. |
| SB-NATIVE-2 | Push registration persists valid tokens and notification taps route to the correct feature. |
| SB-NATIVE-3 | Background refresh safely syncs and backs up without duplicating work or exposing secrets. |
| SB-NATIVE-4 | Widget and Apple Watch show a current, correctly formatted budget snapshot from the shared App Group. |
| SB-SUB-1 | RevenueCat entitlement state, purchase, restore, cancellation, and offline fallback map to product access consistently. |
| SB-OBS-1 | Sentry/PostHog collect allowed diagnostics and analytics with secrets and financial content scrubbed. |
| SB-DATA-1 | CSV/XLSX export, local wipe, and account deletion are explicit, complete, and auditable. |
| SB-QUALITY-1 | Accessibility, responsive layout, localization-safe formatting, and error/offline states meet the same acceptance behavior. |

## Acceptance matrix

Status values: PASS, FAIL, MISSING, or MANUAL. A requirement is accepted only when both implementation columns are PASS.

| Case | Acceptance criterion | Evidence level | React Native evidence | Ionic evidence |
|---|---|---|---|---|
| AC-AUTH-01 | Register, sign in, rotate refresh, sign out; replaying a refresh token revokes its family. | API integration + journey | Required | Required |
| AC-AUTH-02 | Valid Google/Apple identity signs in; invalid issuer, audience, expiry, signature, or unverified identity fails. | unit + API integration | Required | Required |
| AC-OFFLINE-01 | Sign in, go offline, restart, unlock, add an expense, and observe updated totals. | native journey | Required | Required |
| AC-LOCK-01 | Lock policy covers biometric success/failure, passcode fallback, retry limits, and demo bypass. | unit + native | Required | Required |
| AC-HH-01 | Owner shares invite; second device joins after approval and receives full history. | two-device integration + journey | Required | Required |
| AC-HH-02 | Adult cannot perform owner actions; cross-household access fails for every protected endpoint. | authorization matrix | Required | Required |
| AC-HH-03 | Revoked device stops receiving changes and cannot decrypt the next key epoch. | crypto + API integration | Required | Required |
| AC-BUD-01 | Create/edit/delete expense and income offline; all projections update from the same operation log. | domain + journey | Required | Required |
| AC-BUD-02 | A 100.00 transfer changes both balances and leaves spending/income unchanged. | domain + journey | Required | Required |
| AC-BUD-03 | Randomized minor-unit arithmetic has no floating-point drift; division follows the specified rounding policy. | property test | Required | Required |
| AC-BUD-04 | Returns, tags, claims, tax, discounts, dates, bulk actions, and filters cover boundary and invalid inputs. | unit + component | Required | Required |
| AC-PLAN-01 | Year setup, timeline, caps, and sub-budgets produce consistent totals across dashboard and planning views. | domain + journey | Required | Required |
| AC-SAVE-01 | Savings entries, recurring payments, goals, history, imports, and forecasts agree across views. | domain + journey | Required | Required |
| AC-PENSION-01 | Pension contributions, accounts, goals, members, import, and backfill preserve totals and ownership. | domain + journey | Required | Required |
| AC-MORT-01 | Shared golden vectors cover zero-rate, Canadian fixed, variable, accelerated, renewal, and trigger-rate mortgages. | golden-vector unit | Required | Required |
| AC-WISH-01 | Wish lifecycle and collaboration converge across two devices. | domain + journey | Required | Required |
| AC-AI-01 | BYOK consent/key lifecycle and entitlement gates fail closed and never leak provider keys. | unit + API integration | Required | Required |
| AC-AI-02 | Receipt/document extraction remains a draft until confirmation; cancellation persists nothing. | integration + journey | Required | Required |
| AC-BACKUP-01 | Backup/restore round-trips supported data; wrong phrase, corrupt header, and unsupported version fail cleanly. | integration + native | Required | Required |
| AC-BACKUP-02 | Drive backup upload/list/restore and offline/error fallback preserve the local recovery path. | integration + native | Required | Required |
| AC-SYNC-01 | Two offline devices make concurrent changes and converge to byte-equivalent projected state after reconnect. | two-client integration | Required | Required |
| AC-ZK-01 | Automated database/log scan after sync finds no amount, payee, note, category, key, or recovery phrase. | security integration | Required | Required |
| AC-PUSH-01 | Token registration/rotation/deletion works and a notification tap opens the intended object. | API + native | Required | Required |
| AC-BG-01 | Background execution syncs/backs up once, respects network/session state, and is safe to retry. | unit + native | Required | Required |
| AC-WIDGET-01 | App update reaches widget and Watch; household/currency changes replace stale snapshots. | native integration | Required | Required |
| AC-SUB-01 | Purchase and restore change entitlement; cancellation/expiry/offline cache behave consistently. | unit + store sandbox | Required | Required |
| AC-OBS-01 | Runtime error and product event arrive with release context but without secrets or financial fields. | integration | Required | Required |
| AC-DATA-01 | Export opens successfully and local/account deletion removes every owned record and key. | integration + journey | Required | Required |
| AC-UI-01 | Critical flows pass phone/tablet responsive, keyboard, screen-reader labels, dark mode, and offline/error checks. | component + visual/native | Required | Required |

## Reporting

- **Requirement parity** = cases with PASS evidence in both implementations / all cases.
- **Implementation readiness** = cases with PASS evidence for that implementation / all cases.
- MANUAL is visible but does not count as automated PASS.
- Framework-specific tests are diagnostic and do not change requirement parity.
- Every evidence link must point to a runnable test or retained execution artifact.

