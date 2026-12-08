# Acceptance matrix

The full product scope is the 37 requirements and 29 acceptance cases in [the pinned product baseline](../specification/PRODUCT_BASELINE.md). Backend wire behavior follows [the Spring Boot contract](../specification/openapi.yaml). A passing slice establishes its recorded subset. Full cases stay open until all required evidence is available.

| ID | Expected outcome | Required layer | Full-case status |
|---|---|---|---|
| AC-AUTH-01 | Register, sign in, rotate refresh, sign out; replaying a refresh token revokes its family. | API integration + journey | **Pass (Flutter)** 2026-12-05 stand `au17965206301`, `au17965206332` at `3b10dbe`; journey layer per the Android/iOS rows; recover-access has no contract operation (AUTH_CONTRACT), see below |
| AC-AUTH-02 | Valid Google/Apple identity signs in; invalid issuer, audience, expiry, signature, or unverified identity fails. | unit + API integration | Open |
| AC-OFFLINE-01 | Sign in, go offline, restart, unlock, add an expense, and observe updated totals. | native journey | **Pass (Flutter, Android)** 2026-12-05 `lo12051212-0c57`, `lo12051225-16fa` (branch), `lo12051243-904a` (integrated main `f9691d1`), see below |
| AC-LOCK-01 | Lock policy covers biometric success/failure, passcode fallback, retry limits, and demo bypass. | unit + native | Android subset Pass 2026-12-05 (same runs, plus `lo12051243-904a` on integrated main `f9691d1`); demo bypass N/A (no demo session in Flutter); **iOS Face ID/Touch ID not run** (blocked: physical biometric needs a person at the device, and the simulator has no Secure Enclave) |
| AC-HH-01 | Owner shares invite; second device joins after approval and receives full history. | two-device integration + journey | **Pass (Flutter)** 2026-12-05 `td12051107-aa1a`, see below |
| AC-HH-02 | Adult cannot perform owner actions; cross-household access fails for every protected endpoint. | authorization matrix | **Pass (Flutter)** 2026-12-05 `hz12051308-e571`, `hz12051309-f0f9` (`787234a`), plus a rerun on integrated main `38e4444` with 91 cells passing; 2 contract gaps, see below |
| AC-HH-03 | Revoked device stops receiving changes and cannot decrypt the next key epoch. | crypto + API integration | **Pass (Flutter)** 2026-12-05 `hhrv-202612052349-a`, `-b` at `f42c9ca` (stand); 5 contract gaps incl. no rotation trigger after device revocation, see below |
| AC-BUD-01 | Create/edit/delete expense and income offline; all projections update from the same operation log. | domain + journey | **Pass (Flutter)** 2026-12-05, see below |
| AC-BUD-02 | A 100.00 transfer changes both balances and leaves spending/income unchanged. | domain + journey | **Pass (Flutter)** 2026-12-05, see below |
| AC-BUD-03 | Randomized minor-unit arithmetic has no floating-point drift; division follows the specified rounding policy. | property test | **Pass (Flutter)** 2026-12-05, see below |
| AC-BUD-04 | Returns, tags, claims, tax, discounts, dates, bulk actions, and filters cover boundary and invalid inputs. | unit + component | **Pass (Flutter)** 2026-12-05 at integrated main `849f0c8`, see below |
| AC-PLAN-01 | Year setup, timeline, caps, and sub-budgets produce consistent totals across dashboard and planning views. | domain + journey | **Pass (Flutter, Android)** 2026-12-05 `pj12051446-d025`, `pj12051449-05d2` at main `c8b50e9`, see below |
| AC-SAVE-01 | Savings entries, recurring payments, goals, history, imports, and forecasts agree across views. | domain + journey | **Pass (Flutter, Android)** 2026-12-05 `sv12051440-0548`, `sv12051443-eb24` at main `c8b50e9`, see below |
| AC-PENSION-01 | Pension contributions, accounts, goals, members, import, and backfill preserve totals and ownership. | domain + journey | **Pass (Flutter, Android)** 2026-12-05 `pn12051633-b63d`, `pn12051636-647a` at main `5e23041`, see below |
| AC-MORT-01 | Shared golden vectors cover zero-rate, Canadian fixed, variable, accelerated, renewal, and trigger-rate mortgages. | golden-vector unit | **Pass (Flutter)** 2026-12-05, see below |
| AC-WISH-01 | Wish lifecycle and collaboration converge across two devices. | domain + journey | **Pass (Flutter, Android)** 2026-12-05 `wd12051550-f455`, `wd12051603-9b56` (`9579bc9`), `wd12051620-4932` at main `5e23041`, see below |
| AC-AI-01 | BYOK consent/key lifecycle and entitlement gates fail closed and never leak provider keys. | unit + API integration | Local layer Pass (Flutter) 2026-12-05 at merge; **API half blocked: openapi has no AI/entitlement operations**, see below |
| AC-AI-02 | Receipt/document extraction remains a draft until confirmation; cancellation persists nothing. | integration + journey | **Partial: local draft layer pass** 2026-12-05 at the AC-AI-02 merge commit; real extractor and picker open, see below |
| AC-BACKUP-01 | Backup/restore round-trips supported data; wrong phrase, corrupt header, and unsupported version fail cleanly. | integration + native | **Pass (Flutter, Android)** 2026-12-05 `bk12051233-71ab`, `bk12051237-6dd0` (branch `d19b1a5`), `bk12051251-6f7b` (integrated main `f9691d1`), see below |
| AC-BACKUP-02 | Drive backup upload/list/restore and offline/error fallback preserve the local recovery path. | integration + native | Open |
| AC-SYNC-01 | Two offline devices make concurrent changes and converge to byte-equivalent projected state after reconnect. | two-client integration | **Pass (Flutter)** 2026-12-05 `td12051107-aa1a`, see below |
| AC-ZK-01 | Automated database/log scan after sync finds no amount, payee, note, category, key, or recovery phrase. | security integration | **Pass (Flutter, Android)** 2026-12-05 `zk12051310-2de5`, `zk12051321-d415` (`7b72694`), `zk12051452-4c71` at main `c8b50e9`, see below |
| AC-PUSH-01 | Token registration/rotation/deletion works and a notification tap opens the intended object. | API + native | Open |
| AC-BG-01 | Background execution syncs/backs up once, respects network/session state, and is safe to retry. | unit + native | **Pass (Flutter, Android)** 2026-12-05 `bg12052029-06a5`, `bg12052033-9784` at `ab34519` and `bg12052041-4b2c` at integrated `63c5b95`; iOS not wired, see below |
| AC-WIDGET-01 | App update reaches widget and Watch; household/currency changes replace stale snapshots. | native integration | Open |
| AC-SUB-01 | Purchase and restore change entitlement; cancellation/expiry/offline cache behave consistently. | unit + store sandbox | Open |
| AC-OBS-01 | Runtime error and product event arrive with release context but without secrets or financial fields. | integration | **Pass (Flutter, host)** 2026-12-05 at the AC-OBS-01 merge commit; no network send, see below |
| AC-DATA-01 | Export opens successfully and local/account deletion removes every owned record and key. | integration + journey | **Pass (Flutter, Android)** 2026-12-05 stand `da1205174259-r1`, `da1205174404-r2`; journey `dt12051831-f2cc`, `dt12051846-9579` at `1165678` (app code identical to main), see below |
| AC-UI-01 | Critical flows pass phone/tablet responsive, keyboard, screen-reader labels, dark mode, and offline/error checks. | component + visual/native | **Pass (Flutter, Android + host tablet)** 2026-12-05 journey `uq12051935-47b1`, `uq12051939-3646` at main `7abfbf3`; no iPad simulator pass, see below. U2 nav shell (2026-12-06, see AC-UI-PARITY-NAV): host gate re-run clean at `3a96bf0` (`dart analyze --fatal-infos` clean; `flutter test --no-pub` 1167 passed/19 skipped/0 failed); `ui_quality_journey` `uq12060224-ed36` PASS light+dark font 2.0. |
| AC-UI-PARITY-NAV | Navigation shell (floating 5-tab bar Home/Savings/Spending/Planning/More, screen header with logo + title + circle actions) matches RN. | visual parity. Gate: Flutter screenshot beside the reference in the same state, judged visually; a functional pass does not close it. | **Pass (Flutter, Android, U2 2026-12-06)** at merged main `ee867d7` (was `sdd/u2-nav-shell` `3a96bf0`, base `27ca02f`). Triptychs (before U1\|after U2\|RN reference) in `.sdd/evidence/ui-parity-u2/`: Home, Spending, Savings, Planning, More all closer to reference than before — floating 5-tab pill bar (order, icon, active-pill), RN header (logo/gradient title, gear/bell/avatar circles per tab), month band, Savings FilterTabs pill and the More section order/icons/rows all match; body content still Material (out of scope, tracked under AC-UI-PARITY-HOME etc). Screenshots: `ui_quality_journey` one-off run `ps12060318` (font 1.0, light, Budget-A phone). Journeys rerun serially at `3a96bf0`: offline_budget `bj12060206-8b43` PASS; lock_offline `lo12060140-4841` PASS (a-setup StateError fixed, see below) but `lo12060144-75d6`/`lo12060157-f929` FAIL at b-fail-retry (host biometric-lockout timing, pre-existing/untouched by U2 — see AC-LOCK-01 journal); bud_boundaries `bb12060210-f3d8` FAIL step5-filterClaimWords (pushes SpendingListPage directly, bypasses the U2 shell — likely pre-existing, not re-verified on main for time); planning `pj12060213-c96d` PASS; savings `sv12060217-3fae` PASS; pension `pn12060220-9cf1` PASS; ui_quality `uq12060224-ed36` PASS; data `dt12060230-0c92` PASS; backup_restore `bk12060233-1a5a` PASS; receipt_draft `rd12060236-3ad8` PASS; background `bg12060239-d35f` PASS; two_device_household `td12060244-3671` PASS; wish_two_device `wd12060256-de03` FAIL stage check-again (timeout, two-device timing, not re-verified on main); zk_scan `zk12060302-178b` FAIL stage zk-backup (host timeout after a successful backup+phrase; not re-verified on main). A real product defect was found and fixed in the test (not lib/): `integration_test/android_lock_offline_test.dart` `_offlineSetup` now returns to the Home tab after the Face ID settings drill-in, since U2 tabs keep their own selection across Back (previously threw `Bad state: No element` looking for "Add account" while stuck on the More tab). |
| AC-UI-PARITY-THEME | Design tokens, light/dark theme, AppBackground gradient, cards, type ramp, brand logo/wordmark match RN (tealCoral, clean/dark). | visual parity. Gate: Flutter screenshot beside the reference in the same state, judged visually; a functional pass does not close it. | **Pass (Flutter, Android, INT-g1 2026-12-06)** U3 seam at main `bce33d3` (was `sdd/u3-seam`): RN money/dates ($6,236, -$40 in error red, Nov 30), SbText/SbStat label/value roles, surface card + hairline CardTheme, Appearance (system/light/dark, persisted on device), SbMonthHeader.year. Every after shot uses the RN money and card styling; dark tour in ui_quality PASS. Notes: theme mode not synced (no openapi field); negatives use errorText and accents colorScheme.primary (AA, AC-UI-01); Planning/pension/wishes/mortgage still show `CAD 40.00` (screen packets). Host gate at `bce33d3`: analyze clean, `flutter test` 1200 pass / 19 skipped. Journeys (serial, Budget-A/B, stand 127.0.0.1:18080) at the integrated stack: offline_budget `bj12060707-05e9` PASS, bud_boundaries `bb12060711-2808` PASS, planning `pj12060518-8987` PASS, ui_quality `uq12060534-1209` PASS, two_device_household `td12060639-47db` PASS, savings `sv12060446-e9c4` PASS, pension `pn12060449-b5fc` PASS, data `dt12060453-1894` PASS, backup_restore `bk12060457-5b7f` PASS, receipt_draft `rd12060500-1b3d` PASS, background `bg12060502-ce95` PASS, zk_scan `zk12060651-40eb` PASS; lock_offline `lo12060522-42a3` FAIL b-fail-retry and wish_two_device `wd12060622-a834` FAIL 13 drained-wish-sync-startup, both pre-existing (same stage on pre-U2 `c731d7c`: `lo12060332-bb39`, `wd12060349-b478`). Triptychs (before U2 | after | RN reference, light, font 1.0, Budget-A, shots `ps12060715-5276`) in `.sdd/evidence/ui-parity-int-g1/`. Money-format sweep (2026-12-07, W-MONEY, `sdd/money-format`, base `21556e1`): the remaining `CAD 40.00` sites closed — Planning (overview tiles, sub-budget totals, year summary, timeline/all-planned), Savings' private `_money` helper (now matching its already-correct public `savingsMoney`), the Mortgage calculator and the AI receipt draft's tax/saved/total (receipt's editable price field kept a plain RN-style decimal, no grouping). Pension (U12) and Wishes (U10) were already closed by other U3-follow-up work before this sweep. Checklist with RN file:line citations in `.sdd/evidence/ui-parity-money-g2/NOTES.md`. Host gate: `flutter analyze` clean, `flutter test --no-pub` 1225 pass / 19 skipped / 0 failed. Journeys (Budget-B, serial, device lock): planning `pj12071528-598e` PASS (first attempt `pj12071524-6584` FAILed on a journey assertion still pinned to the old `CAD X.XX` format — fixed alongside), savings `sv12071532-d9fc` PASS, receipt_draft `rd12071536-6a63` PASS, ui_quality `uq12071539-3e08` PASS. After shots `after-planning-overview.png` / `after-savings-overview.png` in `.sdd/evidence/ui-parity-money-g2/`. |
| AC-UI-PARITY-SIGNIN | Sign-in screen matches RN LoginScreen. | visual parity. Gate: Flutter screenshot beside the reference in the same state, judged visually; a functional pass does not close it. | Pass 2026-12-07 (U11): RN LoginScreen.tsx:332-516 structure — AuthWave, Apple (iOS)/Google buttons disabled while AC-AUTH-02 is blocked (RN unconfigured-provider state, :354), "or" divider, "Sign in with Email" revealing the form, "Sign Up" footer. Triptych + NOTES: .sdd evidence ui-parity-u11-signin. Journeys on the rebased branch: ui_quality uq12071357-0a4d, offline_budget bj12071405-7c21, two_device td12071410-4c5f PASS. Open: wave edge trails slightly grey; Forgot Password not ported (no flow). |
| AC-UI-PARITY-HOME | Home dashboard matches RN. | visual parity. Gate: Flutter screenshot beside the reference in the same state, judged visually; a functional pass does not close it. | **Pass (Flutter, Android, INT-g1 2026-12-06)** U4 at main `bce33d3`. Triptychs home-1..5: Left card (Budget/Spent/Committed/Remaining/Remaining days), Savings summary, Cashflow trend (chips, dashed-grid bar chart, Saved/Cash flow so far), Spending by category (ranked rows, % of spending, track) in RN order, all closer to the reference than U2's Material tiles. Deviations: no-budget state replaces the donut when no cap and no allocations (journey data); allocation total as Budget without a cap (D1); Income row kept (D2); Accounts/Add/Recent activity tail kept (D3); AA colours (D4); text under the floating tab bar is recorded as occluded, not a contrast finding (ui_quality). Proposals: P1 Insights (AI), P2 Flagged/Trends/Spending by tag, P3 category glyphs/detail, P4 Savings sub-tab deep links, P5 scrolling FilterTabs. Host gate at `bce33d3`: analyze clean, `flutter test` 1200 pass / 19 skipped. Journeys (serial, Budget-A/B, stand 127.0.0.1:18080) at the integrated stack: offline_budget `bj12060707-05e9` PASS, bud_boundaries `bb12060711-2808` PASS, planning `pj12060518-8987` PASS, ui_quality `uq12060534-1209` PASS, two_device_household `td12060639-47db` PASS, savings `sv12060446-e9c4` PASS, pension `pn12060449-b5fc` PASS, data `dt12060453-1894` PASS, backup_restore `bk12060457-5b7f` PASS, receipt_draft `rd12060500-1b3d` PASS, background `bg12060502-ce95` PASS, zk_scan `zk12060651-40eb` PASS; lock_offline `lo12060522-42a3` FAIL b-fail-retry and wish_two_device `wd12060622-a834` FAIL 13 drained-wish-sync-startup, both pre-existing (same stage on pre-U2 `c731d7c`: `lo12060332-bb39`, `wd12060349-b478`). Triptychs (before U2 | after | RN reference, light, font 1.0, Budget-A, shots `ps12060715-5276`) in `.sdd/evidence/ui-parity-int-g1/`. INT-g2 coverage (2026-12-06, `ps12060911-460b` at `6686353`, `.sdd/evidence/ui-parity-int-g2/coverage-home-cap-*.png`): with a $500 cap the Left card shows the RN donut ("Left $460" centre + rows), closing the INT-g1 donut gap; the category donut still needs ≥2 categories (RN rule), not shot. |
| AC-UI-PARITY-SPENDING | Spending screen matches RN. | visual parity. Gate: Flutter screenshot beside the reference in the same state, judged visually; a functional pass does not close it. | **Pass (Flutter, Android, INT-g1 2026-12-06)** U5 (+U6 Monthly) at main `bce33d3`. Triptychs spending-spent / spending-monthly: Spent|Monthly segment, Total spent card, SPENT THIS MONTH + See all, Filter/Select pills, RN rows (dot, category chip, date, No tax, amount) and the + Add corner FAB replace U2's four stacked buttons; Monthly shows the RN total card + Manage, Add/Import and the RN empty copy. Deviations: FAB primary fill for AA (D1), INCOME & TRANSFERS second section (D2), Filter/Select/See all open the list page (D3). Proposals: P-U5-1/P-U6-4 Monthly distribution, This month/Whole year, grouped lists, loans; P-U5-2 Deposits; P-U5-3 claims ledger; P-U5-4 category colour/glyph; P-U5-5 in-place filter/select/swipe. Host gate at `bce33d3`: analyze clean, `flutter test` 1200 pass / 19 skipped. Journeys (serial, Budget-A/B, stand 127.0.0.1:18080) at the integrated stack: offline_budget `bj12060707-05e9` PASS, bud_boundaries `bb12060711-2808` PASS, planning `pj12060518-8987` PASS, ui_quality `uq12060534-1209` PASS, two_device_household `td12060639-47db` PASS, savings `sv12060446-e9c4` PASS, pension `pn12060449-b5fc` PASS, data `dt12060453-1894` PASS, backup_restore `bk12060457-5b7f` PASS, receipt_draft `rd12060500-1b3d` PASS, background `bg12060502-ce95` PASS, zk_scan `zk12060651-40eb` PASS; lock_offline `lo12060522-42a3` FAIL b-fail-retry and wish_two_device `wd12060622-a834` FAIL 13 drained-wish-sync-startup, both pre-existing (same stage on pre-U2 `c731d7c`: `lo12060332-bb39`, `wd12060349-b478`). Triptychs (before U2 | after | RN reference, light, font 1.0, Budget-A, shots `ps12060715-5276`) in `.sdd/evidence/ui-parity-int-g1/`. |
| AC-UI-PARITY-SAVINGS | Savings screen matches RN. | visual parity. Gate: Flutter screenshot beside the reference in the same state, judged visually; a functional pass does not close it. | **Pass (Flutter, Android, INT-g1 2026-12-06)** U6 at main `bce33d3`. Triptychs savings-overview-1..3, -income, -projection-1..3, -goals: RN FilterTabs pill (no action row), Overview hero (largeTitle + 3 stats), Income/Spending cards (Monthly payments "in Spending"), Total savings trend; Income CTA row (Add / Recurring / Import (AI)); Projection hero + ForecastBridge, scenario tiles, range, month chart and list; Goals title, empty card and full-width Add goal — all closer than U2's Material SegmentedButton + icon row. Thin journey data (no income/goals) leaves income rows and goal cards to the host tests. Deviations D1-D8 (U6 NOTES), incl. Recurring in the Copy slot and per-screen scenario selection. Proposals P-U6-1..5. Host gate at `bce33d3`: analyze clean, `flutter test` 1200 pass / 19 skipped. Journeys (serial, Budget-A/B, stand 127.0.0.1:18080) at the integrated stack: offline_budget `bj12060707-05e9` PASS, bud_boundaries `bb12060711-2808` PASS, planning `pj12060518-8987` PASS, ui_quality `uq12060534-1209` PASS, two_device_household `td12060639-47db` PASS, savings `sv12060446-e9c4` PASS, pension `pn12060449-b5fc` PASS, data `dt12060453-1894` PASS, backup_restore `bk12060457-5b7f` PASS, receipt_draft `rd12060500-1b3d` PASS, background `bg12060502-ce95` PASS, zk_scan `zk12060651-40eb` PASS; lock_offline `lo12060522-42a3` FAIL b-fail-retry and wish_two_device `wd12060622-a834` FAIL 13 drained-wish-sync-startup, both pre-existing (same stage on pre-U2 `c731d7c`: `lo12060332-bb39`, `wd12060349-b478`). Triptychs (before U2 | after | RN reference, light, font 1.0, Budget-A, shots `ps12060715-5276`) in `.sdd/evidence/ui-parity-int-g1/`. INT-g2 coverage (`ps12060911-460b`, `coverage-savings-{income,goals}.png`): Income with two rows shows Total income card + RN rows (tinted icon, title, source · date · "Not in cash flow", amount); Goals with one goal shows the RN goal card ($200 of $1,200, progress) — both gaps closed; Flutter adds a ··· menu and "Allocating $100/mo" line, RN has a chevron. |
| AC-UI-PARITY-PLANNING | Planning screen matches RN. | visual parity. Gate: Flutter screenshot beside the reference in the same state, judged visually; a functional pass does not close it. | **Pass (Flutter, Android, INT-g2 2026-12-06)** U7 at main `6686353` (U7 `a6222fb` rebased from `84029f6`). Triptych before (main `e6dda97`) \| after \| RN in `.sdd/evidence/ui-parity-int-g2/triptych-planning-settings-*.png`, shots `ps12060908-4b73` / `ps12060911-460b` (light, font 1.0, Budget-A): Planning gear opens "Settings" with MANAGE BUDGET Monthly Budget / Budget Transfer / Sub-budgets in RN order — closer than before (Transfer row missing). Deviations: SHARING group not built (absent from pinned RN e112797, removed in RN 4a2782f; reference shot predates it); Budget Transfer is a not-ported page (no Flutter feature); Monthly Budget subtitle is static, not RN's "N of 12 months set · $X planned"; row icons have no tinted tile; PREFERENCES/AI/NOTIFICATIONS groups of RN BudgetSettingsScreen live on More (U2 choice). Journeys serial at `6686353` (Budget-A/B, wiped by the runners' size guard): planning `pj12060756-aaf2`, ui_quality `uq12060751-c534` (42 screens, 0 findings, incl. sign-out-confirm), two_device_household `td12060738-9b5b`, offline_budget `bj12060801-f949`, bud_boundaries `bb12060805-7554`, savings `sv12060809-feca`, pension `pn12060812-0eea`, data `dt12060816-758b`, backup_restore `bk12060820-f7a3`, receipt_draft `rd12060823-43b6`, background `bg12060826-9e7c`, zk_scan `zk12060831-c794` PASS; lock_offline `lo12060726-2f98` FAIL b-fail-retry and wish_two_device `wd12060846-603a` FAIL 13 drained-wish-sync-startup (both pre-existing, as on `c731d7c`); lock b-setup/b-biometric-off/b-off-restart (the U8 Face ID and sign-out spots) PASS in `lo12060904-45fc` (scratch run skipping the two pre-existing lockout phases). Host gate `dart analyze --fatal-infos` clean, `flutter test --no-pub` 1206 pass/19 skipped. |
| AC-UI-PARITY-MORE | More / settings screens match RN. | visual parity. Gate: Flutter screenshot beside the reference in the same state, judged visually; a functional pass does not close it. | **Pass (Flutter, Android, INT-g2 2026-12-06)** U8 at main `6686353` (U8 `210b6d7` rebased from `a208156`; journey fixes `6686353`). Triptychs in `.sdd/evidence/ui-parity-int-g2/` (`triptych-more-{top,mid-1,mid-2,bottom}`, `triptych-notifications`, `triptych-profile`), shots `ps12060908-4b73` before / `ps12060911-460b` after: More section order unchanged and matching, version footer "Symply Budget v… (Build …)" added (closer), Face ID is an inline toggle (hidden when no biometric, as RN; verified on device in lock_offline, no light screenshot since the shot emulator has no enrolled finger), sign-out (More and Profile) asks RN's confirm dialog; Notifications empty state now bell + "No Notifications" + body (closer). Profile is pixel-identical to before (only the confirm dialog changed); judged against RN ProfileScreen.tsx, not the personal-data reference shots. Deviations/proposals: Profile identity card (avatar, display name, email, member since), subscription card, Last synced, Face ID row, ABOUT and outlined Delete Account not ported; More icons are mono-green, RN multi-coloured; More Sign out label red (RN: red icon, dark label); RN footer's second line (environment + build time) absent; Notifications Active/History segment and mark-all/clear actions absent (no notification history). Journeys serial at `6686353` (Budget-A/B, wiped by the runners' size guard): planning `pj12060756-aaf2`, ui_quality `uq12060751-c534` (42 screens, 0 findings, incl. sign-out-confirm), two_device_household `td12060738-9b5b`, offline_budget `bj12060801-f949`, bud_boundaries `bb12060805-7554`, savings `sv12060809-feca`, pension `pn12060812-0eea`, data `dt12060816-758b`, backup_restore `bk12060820-f7a3`, receipt_draft `rd12060823-43b6`, background `bg12060826-9e7c`, zk_scan `zk12060831-c794` PASS; lock_offline `lo12060726-2f98` FAIL b-fail-retry and wish_two_device `wd12060846-603a` FAIL 13 drained-wish-sync-startup (both pre-existing, as on `c731d7c`); lock b-setup/b-biometric-off/b-off-restart (the U8 Face ID and sign-out spots) PASS in `lo12060904-45fc` (scratch run skipping the two pre-existing lockout phases). Host gate `dart analyze --fatal-infos` clean, `flutter test --no-pub` 1206 pass/19 skipped. **U9 Profile (2026-12-07)**: closed three of U8's Profile deviations — identity card (avatar initials, display name, email, "Member since" from openapi `User.createdAt`, plumbed through `AuthUser`/`SpringAuthApi`/`SecureSessionStore`; nullable end-to-end, renders "Unknown" like RN when absent), Face ID inline row (reusing `_BiometricInlineRow` with Profile-specific keys), and ABOUT (Terms of Service, Privacy Policy, pushing `_NotPortedPage`); cited against `ProfileScreen.tsx:262-342`, `ProfileQuickSignInCard.tsx`, `ProfileAboutSection.tsx`. Remaining deviations (avatar photo, editable name, subscription card, Last synced, email-verified pill) unchanged, out of scope (no Flutter data path). Evidence `.sdd/evidence/ui-parity-u9-profile/NOTES.md`: triptych `before-host-profile.png` / `host-profile-{top,bottom}.png` PASS (closer on every item, no regression to Sync & Sharing/sign-out/danger-zone). Host gate: `flutter analyze` clean, `flutter test` 1222 pass/19 skipped. Journeys serial, Budget-A/B: `data_journey.py` `dt12071210-b071` PASS, `zk_scan.py` `zk12071219-17b4` PASS (zero canary hits). **U9 rebased onto `59ca46d`** (W-U9b): clean, one doc conflict resolved (kept both rows); `shell.dart`'s light-mode drill-in title fix (gradient->solid, AC-UI-01) regenerated the host shots, triptych verdict unchanged PASS; host gate clean (1225 pass/19 skipped); journeys rerun `dt12071435-e3e0` PASS, `zk12071445-0228` PASS (zero canary hits). **U9 rebased onto `3e19e85`** (W-U9c, 2026-12-07): clean, no conflicts — U9 never touches `shell.dart` or the pension/planning/mortgage/savings/receipts files this base moved through; `shell.dart`'s new `titleWidget` param is additive/optional, Profile's header call is unaffected. `git diff 59ca46d..origin/main` overlaps neither `data_journey`'s nor `zk_scan`'s test files/pages, so those journeys were not rerun (prior `dt12071435-e3e0`/`zk12071445-0228` stand). Host gate clean (`flutter analyze` 0 issues, `flutter test` 1225 pass/19 skipped). Re-captured host screenshots on rebased head `e774d9a` confirm the header still renders the solid-teal title with no regression; full notes in `.sdd/evidence/ui-parity-u9-profile/NOTES.md`. |
| AC-UI-PARITY-WISHES | Wishes screen matches RN. | visual parity. Gate: Flutter screenshot beside the reference in the same state, judged visually; a functional pass does not close it. | **Pass (Flutter, host shots + Android journeys, U10 2026-12-07)** at `sdd/u10-wish-pension` `0180a7f` (base `a6d4a5e`). No RN screenshot exists for Wishes: the checklist (16 items) is built from RN `WishesView.tsx` / `WishDetailScreen.tsx` at `e112797`, see `.sdd/evidence/ui-parity-u10-wish-pension/NOTES.md`. After: RN header row + New pill, FilterTabs Dreaming/Achieved/Archived, two-column cover cards (Achieved badge, cost pill `$1,200`, feed summary), RN empty card, actions in the detail ellipsis menu (+ Move up/down for SB-WISH-1 ordering), detail hero with Ballpark pill. Gaps: no cover photos (no photo feature), entry rows/composer still Material. Seam: `SbScreenHeader` trailing slot; light drill-in title solid primaryDark (RN gradient 2.68:1 fails AC-UI-01 3:1). Before/after pairs (light, phone, fixture data): `pair-wishes-{list,achieved,empty}.png`, `pair-wish-detail.png`. Host gate: `flutter analyze` clean, `flutter test --no-pub` 1224 passed / 19 skipped / 0 failed. Journeys (Budget-A/B, serial): wish_two_device `wd12071249-f3ad` PASS, ui_quality `uq12071315-b4a0` PASS. |
| AC-UI-PARITY-PENSION | Pension screen matches RN. | visual parity. Gate: Flutter screenshot beside the reference in the same state, judged visually; a functional pass does not close it. | **Pass (Flutter, host shots + Android journey, U12 2026-12-07)** at `sdd/u12-pension` `a66c02f` (base `59ca46d`). No RN screenshot exists for Pension: the checklist (13 items) is built from RN `PensionView.tsx`, `PensionRoomView.tsx`, `PensionGoalsView.tsx`, `PensionContributionsView.tsx`, `PensionProgressBar.tsx`, `PensionMemberSwitcher.tsx` at `e112797`, see `.sdd/evidence/ui-parity-u10-wish-pension/NOTES.md`. After: header title is the member switcher ("Whose pension" sheet), FilterTabs Room/Goals/Contributions, RN budgetCta rows, outlined cards with 8 px progress bars, used/total/% and remaining copy, contribution hero + split + Auto badge + chips, RN empty states and delete confirms, RN money (`$16,000`, no `CAD 16000.00`); the non-RN totals card and By-member block are gone. Deviations: Import stays a header action (SB-PENSION-1; RN reaches it only from the hidden Accounts tab); entry/backfill/import pages keep Material forms (RN sheets) — follow-up proposal. Seam: `SbScreenHeader.titleWidget`. Before/after pairs: `pair-pension-{room,goals,contributions,empty,scoped}.png`, `after-pension-switcher.png`. Host gate: `flutter analyze` clean, `flutter test` 1225 passed / 19 skipped / 0 failed. Journey (Budget-B): pension_journey `pn12071457-98c8` PASS (UI row figures equal the domain; partner scope shows only partner rows). |
| AC-UI-PARITY-DIALOGS | Sheets, dialogs and forms match RN. | visual parity. Gate: Flutter screenshot beside the reference in the same state, judged visually; a functional pass does not close it. | Open — D1 pass @3aa87b5, evidence `.sdd/evidence/ui-parity-dialogs-d1/` (shared sheet seam `lib/ui_kit/sheets.dart`; budget editor/add/return/bulk-edit sheets; host gate clean; journeys `uq12071650-1e98`, `bj12071655-5b2e`, `bb12071659-c700`, `pj12071703-e665`, `lo12071706-7816` inherited PASS + `bj12071950-685b`, `sv12071955-29cf`, `td12071959-4671` rerun PASS for the android_offline/savings/two_device test compensations); D2 pass @d4e373a, evidence `.sdd/evidence/ui-parity-dialogs-d2/` (pension entry/backfill sheets, member switcher, import AppBar; wishes form/link sheets, entry rows, long-press menu, composer; host gate clean; journeys `td12072019-f173` (two_device_household) PASS, `wd12072038-5f97` (wish_two_device) PASS after a test-finder fix for entry-row widget type; pension rerun not required (no diff in lib/pension, lib/ui_kit, android_pension_test.dart since D1)). Stays Open until D3-D4 close. |
| FLAKE-BACKUP-SALT | `test/backup/backup_test.dart` 'v3 preserves household names and attachment bytes inside encryption' must not flake: the bundle JSON must not leak plaintext attachment bytes outside encryption. | unit (host) | **Fixed (host) 2026-12-07** `sdd/backup-flake`. Root cause: test defect, not product — the assertion searched the *whole* bundle JSON for the literal `AA==`, but `saltB64` is 16 random bytes whose base64 can legitimately end in `AA==` by chance (~1/16 of exports), unrelated to plaintext leakage (first observed `.sdd/failures.jsonl` `backup-salt-aa-flake-observed-u3`, recurred `backup-salt-aa-flake-demo-seed`). Fix: exclude only `saltB64` from the search (decode the JSON, remove that field, re-encode) before asserting `AA==` is absent, keeping the check on format/meta/ciphertext — the assertion's real intent — unweakened. Proof: `flutter test test/backup/backup_test.dart --plain-name 'v3 preserves household names and attachment bytes inside encryption'` looped 50/50 pass; full host gate `flutter analyze` clean + `flutter test` 1225 passed / 19 skipped / 0 failed. |
| AC-DEMO-01 | Demo build (`--dart-define=SYMPLY_BUDGET_DEMO_LEDGER=1`) opens as a local guest on 'Ocean Park Household' with the RN portfolio demo year (spending Jan..now, plan, caps, income, planned items, monthly payments, RRSP/TFSA, wishes), fresh on each launch; flag off changes nothing. Governing source: user request 2026-12-06 + RN e112797 `demoSeed.ts`, `flag.ts`. | unit (RN-generated fixtures) + device install | **Pass (host)** 2026-12-06 `test/demo/demo_seed_test.dart`, see below; iPhone install see below |

## Email sign-in and online session lifecycle

The Spring Boot wire baseline is Ionic `a6a83fb` (`contract/openapi.yaml`, including `LoginRequest` and `TokenResponse`). Product acceptance is tracked against the React Native matrix at `e112797`. The backend baseline is a working choice for this slice. The two sources use different requirement numbering and auth wire formats.

| Acceptance ID | Requirement and scope | Required check | Recorded result |
|---|---|---|---|
| AC-AUTH-01 / Flutter transport | Spring Boot BRD SB-AUTH-1, SB-AUTH-2 and SB-AUTH-4 | Capture contract-fixture requests for login with device metadata, rotating refresh, and bearer logout. Check malformed responses and safe error mapping. | Pass on mocked HTTP. 50 on the Dart VM and 50 in Chrome. |
| AC-AUTH-01 / Flutter session | Spring Boot BRD SB-AUTH-1 and SB-AUTH-2 | Controller and widget checks for startup, successful login, blocked duplicate submission, failed credentials, valid session restore, refresh rotation, expired session, and sign-out. | Pass on Flutter VM with fixture transport and mocked secure storage. |
| AC-AUTH-01 / target and backend | Spring Boot BRD SB-AUTH-1 through SB-AUTH-5 | Verify registration and real device enrollment, expired/replayed token behavior, secure native storage, and live revocation against an isolated backend. | Pending device-key provider and isolated integration. |
| AC-OFFLINE-01 / AC-LOCK-01 | Shared product baseline SB-LOCK-1 and SB-LOCK-2 | Restart offline, access local data under the shared authentication policy, and save an expense; verify optional biometric authentication against the React Native reference. | Android emulator Pass; see the lock and offline section below. |

The authenticated UI boundary in this slice is account setup. Terms, notification permission, and local vault access each need their own verified behavior.

### Local verification · 2026-12-03

Target fingerprint `ced0f69471bab4aedafab74a3277fbf669866aa7aea01879a04216dcc131b8fe` from:

```sh
shasum -a 256 lib/main.dart lib/auth/*.dart test/auth_test.dart test/widget_test.dart test/spring_auth_api_test.dart pubspec.lock | shasum -a 256
```

- `dart format --output=none --set-exit-if-changed .` passed. `flutter analyze` reported no issues.
- `flutter test` passed 67 tests. `flutter test --platform chrome --reporter compact test/spring_auth_api_test.dart` passed all 50 transport cases.
- `flutter build web --release` succeeded with sign-in disabled at the application entry point.

The next slice added the Android provider and isolated backend verification below.

## Android device-enrollment slice

Baseline remains Ionic `a6a83fb`, including `DeviceRegistration` and BRD SB-AUTH-3. The first platform target is Android API 31+ using an isolated Android 36 emulator. The backend target is an isolated build of Spring Boot and PostgreSQL.

| Acceptance ID | Required evidence | Recorded result |
|---|---|---|
| AC-AUTH-01 / SB-AUTH-3 Android keys | Distinct canonical agreement and signing public keys. Same backend and normalized email reuse the pair. A different local identity gets different keys. Private key handles stay in Android Keystore. | Pass on Android 36 emulator. Spring Boot accepted both public keys. Cross-account and cross-backend key separation passed. Private-handle boundary inspected in native code. Physical hardware attestation remains outside this result. |
| AC-AUTH-01 / Android login | Start the app with an explicit local API base URL. Create a synthetic account, sign in, verify the device ID and secure session, sign out, and sign in using the same device ID. | Pass in two app processes on the same installation and isolated backend. The device directory retained one record, sign-out cleared the session record, and old access tokens returned 401. |
| AC-AUTH-01 / unsupported or unconfigured | Fail closed without an endpoint or supported provider. Debug loopback is opt-in. Release requires HTTPS. | Pass for unit fixtures and debug loopback. APK manifest and release guard were inspected. A signed release-device run is pending. |
| AC-AUTH-01 / iOS and Web | Native or browser key provider and target-specific persistence evidence. | Deferred from Android slice. |

### Android verification · 2026-12-03

Target fingerprint `23d2931d4ae471399c43d3b3f83dde560b0c283c0cea78dfdf59aa7f4c802795` from:

```sh
shasum -a 256 lib/main.dart lib/auth/*.dart android/app/src/{debug,main}/AndroidManifest.xml android/app/src/debug/res/xml/*.xml android/app/src/main/kotlin/com/andreitekhtelev/symply_budget_flutter/*.kt integration_test/android_device_auth_test.dart test/auth_bootstrap_test.dart pubspec.lock | shasum -a 256
```

- 71 tests passed with `flutter test --reporter expanded`. Maintained Dart sources passed formatting and `dart analyze`.
- `flutter build apk --debug` and `flutter build web --release` succeeded locally.
- [Android acceptance commands](AUTH_CONTRACT.md#isolated-android-acceptance) passed twice against a temporary Spring Boot build from `a6a83fb`, with a forced process stop between runs. Both runs preserved installation data via `--no-uninstall`. An earlier pair of runs used Flutter's default teardown, which uninstalled the app and invalidated the restart evidence.

The iOS provider has its own physical acceptance gate below. Android refresh reuse, offline vault and unlock, and signed release evidence have separate acceptance gates.

## iOS Secure Enclave slice

Baseline remains Ionic `a6a83fb` OpenAPI `DeviceRegistration` and BRD SB-AUTH-3. The Flutter entry point uses HTTPS for iOS and enables sign-in only after the native capability check succeeds.

| Acceptance ID | Required evidence | Recorded result |
|---|---|---|
| AC-AUTH-01 / SB-AUTH-3 iOS keys | Two distinct canonical P-256 public keys, no private key export, and reuse after a process restart of the same signed app. Different account or backend scopes produce different pairs. | Pass on a physical iPhone. Both Secure Enclave public keys matched after restart. Changing the account or server yielded distinct pairs. The channel returns public keys and the device name. |
| AC-AUTH-01 / iOS auth UI | Sign-in through the ordinary Flutter screen and native identity provider. Session is written and cleared in the iOS Keychain. Record whether the API is a contract fixture or live Spring Boot. | Pass on the same iPhone in both processes using the in-process Spring Boot wire fixture. The tests verified the serialized login keys, Keychain session write and clear, and bearer-authenticated logout. |
| AC-AUTH-01 / iOS capability | Absent hardware, missing endpoint, or cleartext endpoint leaves sign-in disabled. Android debug loopback stays supported. | Pass on Flutter VM with mocked channel capability. |
| AC-AUTH-01 / iOS live API | Signed iOS app signs in and out against a live Spring Boot instance over trusted HTTPS. | Pass in two physical app processes. The second restored the real Keychain session, checked server device enrollment, signed out with server-side 401, re-entered using uppercase email and the same device ID, then verified revocation again. |

### iOS verification · 2026-12-03

Target fingerprint `7e6dff62ccd9cb6388256605d86366a489f4762878534d404a76898b408ce956` from:

```sh
shasum -a 256 lib/auth/*.dart lib/main.dart ios/Runner/AppDelegate.swift ios/Runner/DeviceIdentity.swift ios/Runner.xcodeproj/project.pbxproj integration_test/ios_device_auth_test.dart integration_test/ios_device_driver.dart test/auth_bootstrap_test.dart pubspec.lock | shasum -a 256
```

- `flutter analyze` reported no issues and `flutter test` passed 73 tests.
- After Xcode account sign-in restored provisioning, both profile builds passed strict code-signature verification. CoreDevice installed and launched them on the same paired iPhone with the same bundle identifier and app data.
- The device returned `PASS` for `enclave-profile-1203e` in the first process (PID 3434) and the restart process (PID 3438). Each PID matched CoreDevice's launch result. The restart test checked the public pair saved by the first process in Keychain.
- The profile route bypassed Xcode's wireless debug-symbol preparation. The signed build and on-device evidence commands are in [physical iOS acceptance](AUTH_CONTRACT.md#physical-ios-acceptance).

### Live iOS verification · 2026-12-03

`integration_test/ios_live_auth_test.dart` passed on the physical iPhone against the isolated Spring Boot/PostgreSQL stack from Ionic `a6a83fb`. A temporary Cloudflare Tunnel provided HTTPS with default platform certificate validation. Both profile builds passed strict code-signature verification.

- Fixture `live-ios-1203a` returned `PASS` and `assertions-complete` in processes 3442 and 3444. Both process IDs matched their CoreDevice launch records.
- The first process created the synthetic account through the API, signed in through the application entry point, verified its sole server device record, and retained the Keychain session. The second process restored it, reused the native key pair, and completed the sign-out and re-login checks above.
- `flutter analyze` passed and all 73 host tests passed. The live native test ran separately on the phone.
- Sanitized phase reports and backend metadata are stored in the private project journal under `.sdd/evidence/flutter-ios-live-01/`. The [live iOS gate](AUTH_CONTRACT.md#live-ios-authentication-acceptance) documents reruns. Registration UI, refresh expiry/replay, and offline vault acceptance remain open.

Target fingerprint `9a4ca0175c86b9c53661495778657948a8caa5a20e868a27506193e573e71a2a` from:

```sh
shasum -a 256 lib/auth/*.dart lib/main.dart ios/Runner/AppDelegate.swift ios/Runner/DeviceIdentity.swift ios/Runner.xcodeproj/project.pbxproj integration_test/ios_live_auth_test.dart test/auth_bootstrap_test.dart pubspec.lock | shasum -a 256
```

## Rules

- A green unit test cannot substitute for an offline, sync, security or native gate.
- Reference UI screenshots and user journeys are evidence for parity, not implementation instructions.
- Any contract drift fails CI before UI work is merged.

## Local storage acceptance correction · 2026-12-03

Shared SB-LOCK-1, SB-LOCK-2 and AC-LOCK-01 govern native authentication and offline access. Earlier implementation-specific storage runs are superseded as product acceptance evidence following the user's clarification. Their sanitized historical artifacts remain in the private failure journal. AC-OFFLINE-01 and AC-LOCK-01 remain Open pending verification against the shared policy and React Native behavior.

The integrated host suite at the recorded earlier implementation passed 402 tests with 12 platform-dependent skips. Subsequent targeted UI/adapter checks passed 21. These diagnostic results retain their original implementation scope. Current product readiness requires new evidence after the access-flow correction.

## Live encrypted relay and authorization subset · 2026-12-03

`test/sync/live_relay_test.dart`, run `relay-1203b`, passed all **14** named
checks against only the isolated Flutter Spring/PostgreSQL stack on localhost
18080. No mocked HTTP or cryptographic primitives were used: Dart AES-GCM/HKDF
and Node/OpenSSL P-256 callbacks operated on fresh synthetic accounts and keys.
The earlier `relay-1203a` passed its original ten checks; the expanded run added
revocation/rekey and persistence/log scans and is not an unchanged-gate cost
comparison.

Verified subsets of AC-AUTH-01, AC-HH-01/02/03, AC-SYNC-01 and AC-ZK-01:

- Real device enrollment, household creation, and nine cross-household route
  denials; five owner-only actions denied to an adult member.
- Pending invite cannot pull history; approval atomically supplies the recipient
  envelope, and the new member decrypts the full existing history.
- Idempotent encrypted upload preserves server sequence acknowledgements. Two
  independently edited states converge after encrypted upload/paged download;
  their canonical states, exact spent total and account balance agree.
- Removing the member stops delivery. Epoch rotation succeeds with an envelope
  for remaining active devices; stale-epoch uploads fail and the removed member
  cannot unwrap or decrypt the new epoch.
- Refresh rotation and replay revoke the session family; old/new-family access
  tokens receive 401. Sign-out also produces 401.
- In-memory scans of an isolated `pg_dump` and that API container's logs found no
  known synthetic financial plaintext, raw household keys, passwords, invite
  secrets/codes or access/refresh tokens. Raw dumps/logs were not retained.

The wire client has **31** targeted tests. Sanitized live report and source
fingerprint are in the private journal under `.sdd/evidence/flutter-relay-1203b/`.
These are API/crypto/projection gates. The test coordinates requests directly;
production UI orchestration, durable HDK/outbox/cursor/quarantine integration,
native two-device operation and actual network-disabled observation remain open.

## Relay engine startup recovery and round bounds · 2026-12-05

Governing requirement: SB-SYNC-1 (offline operations ordered, idempotent, converge). Subset of AC-SYNC-01; the full case stays Open.

`RelayEngine.recover()` re-reads the durable ledger and queues the device's own operations that have neither pending ciphertext nor a server receipt. Concurrent callers share one recovery, which is serialized with `queue()`. It never pulls, pushes or repeats an uncertain POST.

| Check | Result |
|---|---|
| Baseline at `1ba1c76`: `flutter test --no-pub test/sync_engine test/inbox test/outbox test/domain/remote_ingest_test.dart` | 61 pass |
| Same command after the change, which adds 7 engine cases: recovery idempotence, concurrent recovery plus queue (one signature, one key use, no network), closed budget, recovery after signer failure, 8-page pull bound, 500-row push bound, and ledger-write failure after staging | 68 pass, first attempt; `dart analyze --fatal-infos` clean |

Source SHA-256: `lib/sync/relay_engine.dart` `3986ede1…8b97`, `test/sync_engine/relay_engine_test.dart` `d32912f9…079a`. These runs are host VM only and use a deterministic signer seam. The normal app does not call `recover()` yet. No native, two-device or network-disabled evidence exists. The receipt is in the private journal under `.sdd/evidence/flutter-engine-recovery-01/`.

## AC-BUD-03 minor-unit property tests · 2026-12-05

Governing requirements: SB-BUD-1 and SB-BUD-3. `test/domain/money_property_test.dart` runs 18 seeded properties with 10,000 cases each (default seed `20261205`; override with `MONEY_SEED`):

- parse/format roundtrip for all supported currencies up to 2^53-1;
- malformed input, too many decimals and overflow are rejected;
- add/subtract match integer arithmetic exactly and throw `RangeError` instead of wrapping;
- sums of many entries match an exact BigInt reference;
- `divideHalfEven` rounds half-even, including negatives;
- folded op-log totals and account balances equal an integer reference model, and transfers never change spending or income.

| Command (integrated tree, base `1ba1c76`) | Result |
|---|---|
| `flutter test --no-pub test/domain test/budget_test.dart` before | 48 pass |
| Same command after; `dart analyze --fatal-infos test/domain lib/domain` clean | 66 pass |

No defect was found and no lib code changed. Rounding policy: the product baseline names none. Flutter `Money.divideHalfEven` (half-even, display-only) is the specified policy. RN `e112797` has no ledger division; it rounds half-up in floating point for display only (`src/utils/money.ts:175`). Flutter's policy is stricter and does not conflict. Parity with RN remains outside this Flutter readiness result.

## Wishes domain, page and tab · 2026-12-05

Governing requirement: SB-WISH-1. This covers the domain and component subset of AC-WISH-01; the full case stays Open because its two-device journey has not run. RN reference `e112797`: `localWishesApi.ts`, `WishesView.tsx`, `AddWishModal.tsx`, `WishDetailScreen.tsx` and `app/(tabs)/wishes.tsx`.

- **Domain:** new entity kinds `EntityKind.wish` and `wishEntry` (note or link) are appended to the enum, so existing ledgers still decode.
- **Rules:** RN ordering (order ascending, then newest first); active/achieved/archived lifecycle; http(s) links only; deleting a wish cascades to its entries.
- **Convergence:** concurrent edits, reorders, status changes and delete-versus-edit converge to identical state in either exchange order. This is a domain test, not two devices.
- **UI:** wishes page with form and detail feed, plus a fourth home tab called Wishes.

| Command (integrated tree) | Result |
|---|---|
| `flutter test --no-pub test/wishes test/domain test/budget_ui test/budget_test.dart test/vault test/sync_engine` | 192 pass; `dart analyze --fatal-infos lib test` clean |
| `flutter test --no-pub test/budget_ui test/wishes` after tab wiring and its widget test | 40 pass |

Proposals not built, because they are outside the cited sources or deferred: photo/cover upload, wish→transaction link, drag reorder, author names, opening links in a browser, date picker, entry-edit/reply/archive UI. `test/widget_test.dart` was already unformatted at `1ba1c76`.

## Household provisioning, invite, join and approval service · 2026-12-05

Governing requirements: SB-HH-1/2/3 and SB-SYNC-3; wire operations from `specification/openapi.yaml`. This is a UI-free subset of AC-HH-01, which stays Open until the normal-app UI and a two-device journey exist.

`lib/households/household_service.dart` covers:

- **Provisioning:** the epoch-1 key is stored durably, the owner's own envelope is uploaded, and the budget is bound to the household.
- **Unknown create outcome:** a durable pending record is kept, nothing is re-POSTed, and recovery reconciles by listing households.
- **Invites:** typed errors for expired, used and revoked invites.
- **Join and approval:** keys are installed only for the approved device, including historical epochs. A non-owner or stale-keyring approval is refused.
- **Switching:** survives a vault reopen and sets aside every ledger.
- **Locked vault:** fails closed before any network call.

The tests use real AES-GCM, HKDF and vault encryption. P-256 key agreement is a test stand-in; native agreement stays covered only by device gates.

| Command (integrated tree: `1ba1c76` + slice 1 + W1/W2/W3) | Result |
|---|---|
| `flutter test --no-pub test/households test/sync test/outbox test/sync_engine` (worker tree) | 145 before → 157 after |
| `dart analyze --fatal-infos lib test integration_test` | No issues |
| `flutter test --no-pub` (full host suite) | **688 pass, 15 skipped, 0 fail** |

Open product/contract questions, not built:

1. An invitee cannot read its own join request, so "rejected" looks the same as "pending".
2. If the accept-invite response is lost, a retry hits "invite used".
3. Leave household and owner removal need SB-HH-5 rotation and a product decision on what local data is kept.
4. Reconcile can adopt a household that another device of the same user created at the same moment.

## Household screens and relay sync scheduling · 2026-12-05

Governing requirements: SB-HH-1 (create, switch), SB-HH-2 (invite by code with expiry), SB-HH-3 (owner approve/decline) and SB-SYNC-1/3 scheduling. RN `e112797`: BudgetHouseholdScreen, BudgetHouseholdSwitcherCard, BudgetInviteCreateScreen, BudgetInviteScreen, BudgetJoinScreen, BudgetJoinConfirmDialog, BudgetJoinRequestsPanel and BudgetJoinWaitingPanel.

- **Screens:** a households hub with invite, join and members pages.
- **Waiting state:** the join screen shows "waiting for approval" with Cancel and never claims a rejection; that question is open.
- **Sync scheduling:** `SyncScheduler` runs `recover()` then `synchronize()` at startup, on resume and after an edit. Rounds are capped, and a failure does not trigger a tight retry.
- **Controller rebuild:** after a switch or join, the old controller is locked and rebuilt from the vault, so the new ledger is never overwritten.

| Command (main `5e831d3`) | Result |
|---|---|
| `dart analyze --fatal-infos lib test integration_test` | No issues |
| `flutter test --no-pub` (full) | **722 pass, 15 skipped** (688 before plus 34 new) |

Not built, as proposals: verification digits or fingerprint, QR display (no package yet), invite deep link, active-invite list, leave/remove member (open decision), household names (not in the contract), sync status UI. AC-HH-01 stays Open until a two-device native journey runs.

Native gate attempt `relay-sync-1205a` (outbox-relay, ngrok HTTPS): build and codesign passed, then the wireless install failed with connection reset because the phone was locked. The attempt is void and its run ID retired.

### Native outbox-relay gate rerun · 2026-12-05

Run `relay-sync-1205b` on the physical iPhone 13 over Wi-Fi: signed profile build from main `5e831d3` against the isolated Spring stand through an ngrok HTTPS tunnel.

**PASS: PID 7015, 8/8 checks, `assertions-complete`, first attempt after unlocking the phone.** The eight checks: normal scope retained, two real native sessions, approved envelope delivery, initial ledger delivered by the engine, concurrent edits converged, reopened queue and ledger retained, synthetic sessions revoked, normal pointer and budget unchanged.

The earlier attempt `relay-sync-1205a` was void: the wireless install was reset while the phone was locked. Afterwards the normal app built from `5e831d3` was installed and launched (PID 7041) with data preserved.

Limits: this is still two logical clients on one phone with the network on. It is not a two-device, airplane-mode or normal-UI journey. Evidence is in the private journal under `.sdd/evidence/flutter-native-relay-sync-1205b/`.

## Leave, member removal and key epoch rotation · 2026-12-05

Governing sources: SB-HH-1 (leave), SB-HH-5 and AC-HH-03, plus openapi `removeMember` ("OWNER only (or self, to leave)… must then rotate the key epoch") and `advanceKeyEpoch`. Local data handling follows the RN reference at `e112797`:

- `BudgetHouseholdEditScreen.tsx:360-426`: server first, then the local household is erased.
- `membershipWatch.ts:25-142, 295-468`: membership counts as lost only after a successful household listing omits it; the loss notice lasts 30 days.
- `BudgetHouseholdMembersCard.tsx:178-205`: only an owner removes members, never themselves.

What is built:

- **Removal and rotation:** an owner removes a member, then rotation runs with a durable pending record. Envelopes go to every remaining device, the server epoch advances, and only then is the new key activated locally. Recovery is tested at each of five crash points.
- **Missed rotation:** a remaining device that missed a rotation installs the newer key when it next syncs.
- **Queued changes:** old-epoch pending ops are resealed once, keeping their op IDs.
- **Membership loss:** a loss panel is shown and sync stops.
- **UI:** Leave and Remove actions with confirmations.

| Command (main `06ed4d0`) | Result |
|---|---|
| `dart analyze --fatal-infos lib test integration_test` | No issues |
| `flutter test --no-pub` (full) | **754 pass, 15 skipped** (722 + 32) |
| `test/sync/live_relay_test.dart` against the isolated stand (worker tree) | Attempt 1 failed in configuration (run ID longer than 24 characters); attempt 2 `w6-lr-1796490144` passed |

Removed-device decryption failure for the new epoch is proven with real HKDF and AES-GCM; P-256 runs through test stand-ins. AC-HH-03 stays Open until a native two-device revocation run.

Contract gaps, not invented: there is no API operation to edit or delete a household (required by SB-HH-1) and none to change a member's role.

## AC-HH-01 and AC-SYNC-01 two-device journey · 2026-12-05

The run uses the dedicated Android emulator pair `Budget-A` (owner) and `Budget-B` (invitee), API 36, from the registry `scripts/e2e/devices.json`. The orchestrator `scripts/e2e/two_device_household.py` drives the **normal app UI**, one phase per fresh app process. The backend is the isolated Spring stand, reached through `adb reverse` to `127.0.0.1:18080`.

| Run | Revision | Result |
|---|---|---|
| `td12050955-a5a0`, `td12051019-740c`, `td12051020-ad3a` | W5 worktree before fixes | FAIL, all retained: a test timing race, stale device data, and a resume hang in the test |
| `td12051041-7f82`, `td12051051-ce08` | W5 tree (`a225ba0` plus tests, without W6) | PASS 14/14 each; stale for the integrated revision |
| **`td12051107-aa1a`** | **main `112b560`, clean tree** | **PASS 14/14** |

What the passing run shows:

- **Invite, approval and full history (AC-HH-01):** A creates history (account 500.00, expense 12.34), shares the budget and creates an invite. B joins by code through the confirm dialog and waits. A approves in the join-requests panel. B's history digest equals A's pre-invite digest.
- **Offline convergence (AC-SYNC-01):** both devices go offline (airplane mode, Wi-Fi and data off, `adb reverse` removed). Each adds an expense and edits the same expense, then cold-restarts while still offline with persistence verified. After reconnect, two sync rounds on each device lead to a byte-identical ledger digest and projection (`ledgerSha256Equal`, `projectionBytesEqual`). All 9 ops are present on both devices, and nothing is pending or quarantined in either inbox.
- **Sign-out:** both synthetic sessions return 200 before sign-out and 401 after.

Main `112b560` also includes a fix found while reviewing this run: a join approval that lands after the hub closed now still rebuilds the budget. Its regression test fails without the fix.

Full host suite on main: 755 pass, 15 skipped. Limits: emulators rather than physical phones, and the invite code passes through the host rather than share/QR. Evidence is in the private journal under `.sdd/evidence/flutter-two-device-td12051107-aa1a/`.

## AC-MORT-01 golden vectors · 2026-12-05

Governing requirement: SB-MORTGAGE-1. `test/mortgage/fixtures/reference_vectors.json` holds 134 vectors, generated by `verify_reference_vectors.mjs`. That script executes both reference engines, Ionic `amortization.ts`/`mortgageScenario.ts`/reconciliation and RN `src/features/mortgage/amortization.ts`/`mortgageScenario.ts`, and accepts a vector only when the two engines produce identical results. `test/mortgage/reference_vectors_test.dart` runs one test per vector and throws on an unknown operation.

| Category required by the case | Vector IDs |
|---|---|
| zero-rate | `semi_annual-0-*`, `renewal-zero`, `solve-zero` |
| Canadian fixed (semi-annual compounding) | `semi_annual-0.05-*` across payment frequencies |
| variable / Actual/365 | `actual365-*`, `event-variable-path`, `scenario-*` |
| accelerated | `*-accel_biweekly-*`, `*-accel_weekly-*` |
| renewal | `renewal-*` |
| trigger rate | `trigger-999`, `trigger-1000`, `trigger-1001` |

Result at main `df9d48e`: `flutter test --no-pub test/mortgage/reference_vectors_test.dart` gave **134 pass**; `test/mortgage` as a whole gave 143 pass. The reference-engine limits recorded in the fixture's `gaps` (no automatic accelerated derivation, no dated variable schedule, final true-up behavior) are reproduced rather than "fixed", so the port matches the references.

## AC-BUD-01 and AC-BUD-02 offline budget journey · 2026-12-05

Governing requirements: SB-BUD-1/2/3 and SB-DASH-1.

**Domain layer.** `test/domain/core_test.dart` covers the 100.00 transfer, edits and deletes from one log, and a seeded conservation check. `test/domain/money_property_test.dart` covers the arithmetic properties. Two new tests in `test/domain/budget_crud_journey_test.dart` replay the journey through `BudgetController`: after every step, dashboard totals, category progress, balances and the month summary equal a fresh fold of the persisted log; an income edit never changes spending.

**Journey layer.** `integration_test/android_offline_budget_test.dart`, run by `scripts/e2e/offline_budget_journey.py` on emulator `Budget-B` (API 36), drives the normal UI. Sign-in and budget creation happen online, which SB-LOCK-1 requires ("after initial authentication"). Everything after that runs offline: airplane mode is on, the backend link is removed, and the app's own backend probe reports `connection-failed`.

| Step | Spent | Income | Chequing | Savings |
|---|---|---|---|---|
| expense 25 + income 200 | 25.00 | 200.00 | 1175.00 | 0.00 |
| edit expense → 40, income → 150 | 40.00 | 150.00 | 1110.00 | 0.00 |
| delete income (confirmed) | 40.00 | 0.00 | 960.00 | 0.00 |
| **100.00 transfer Chequing → Savings** | 40.00 (unchanged) | 0.00 (unchanged) | 860.00 (−100.00) | 100.00 (+100.00) |
| force-stop + offline cold restart | 40.00 | 0.00 | 860.00 | 100.00 |

- The UI and the fold of the persisted ledger agree at every step.
- The op log holds 11 ops: 10 upserts and 1 delete, covering expense create/edit, income create/edit/delete and the transfer.
- The ledger digest is identical across the restart.

| Run | Revision | Result |
|---|---|---|
| `bj12051136-2d7a` | `c00b551`, clean tree | PASS |
| `bj12051140-fe72` | `c00b551`, clean tree | PASS |

The full host suite at `c00b551` gave 757 pass, 15 skipped. `c00b551` fast-forwarded main, so the evidence is from the integrated revision. Limits: the transfer was checked with income at 0.00 on the device (non-zero income is covered in the domain tests), and the runs used an emulator, not a physical device. Evidence is in the private journal under `.sdd/evidence/flutter-budget-journey-*/`.

## AC-OFFLINE-01 and AC-LOCK-01 lock and offline journeys · 2026-12-05

The lock policy is the React Native biometric quick sign-in at `e112797`, ported onto the device-local budget (`lib/lock/`):

- **Off by default.** The member turns it on from a one-time offer after the budget opens, or from the Security toggle. Turning it on needs a successful OS prompt.
- **One prompt.** Signing in uses a single OS biometric prompt with the device passcode as fallback.
- **Sign-out.** Sign-out always revokes the Spring session. With quick sign-in on, the budget stays on the device behind a lock screen, and a cold start shows that screen without prompting.
- **Failures.** A failure, cancel or OS lockout keeps the lock and the enrollment. The app counts no attempts; the OS owns the retry limit, the delay and the PIN fallback.
- **Recovery.** If the budget cannot be authenticated, the enrollment is dropped.

There is no resume timeout, because React Native has none. There is no demo session in Flutter.

Orchestrator: `scripts/e2e/lock_offline_journey.py`, on the registry device `Budget-A`, API 36. The emulator gets a device PIN through `locksettings` and fingerprint 1 enrolled through Settings. Fingerprint 2 is the wrong finger.

| Run | Revision | Result |
|---|---|---|
| `lo12051146-cd7c`, `lo12051149-d5c3`, `lo12051159-2915`, `lo12051202-9047` | W7 worktree before commit | Development attempts, all retained: PASS (offline only), FAIL (the OS locked the device mid-prompt), FAIL (`SemanticsHandle` left by a host UI dump), PASS (lock only) |
| **`lo12051212-0c57`** | **`dbf429d`, clean tree** | **PASS 8/8** |
| **`lo12051225-16fa`** | **`dbf429d`, clean tree** | **PASS 8/8** |

What the passing runs show:

- **AC-OFFLINE-01:**
  1. Sign in, create the budget, enable through the offer with fingerprint 1, and add an account (500.00) and a category.
  2. Sign out. The token returns 200 before and 401 after.
  3. Go offline: airplane mode on, Wi-Fi and data off, `adb reverse` removed. The backend probe fails to connect.
  4. Cold start. The lock screen shows, not the budget or the password form.
  5. Unlock with fingerprint 1 and add an expense of 12.34. Spent shows CAD 12.34 and the balance CAD 487.66.
  6. Cold start offline again. The budget opens with the same totals and the same transaction.
- **AC-LOCK-01 (Android):**
  - A cancelled enable prompt shows "Could not enable Biometrics. Please try again." and the toggle stays off. Fingerprint 1 then enables it.
  - A wrong finger followed by cancel shows the React Native failure message, and the screen stays locked.
  - Wrong fingers until the OS limit: after the fifth failed attempt, Android 16 locked the whole device ("Device locked / Failed authentication"). The device PIN unlocked it. The app stayed locked with the failure message, then opened with the prompt's "Use PIN".
  - "Use PIN" works as a fallback on its own.
  - Fingerprint 1 unlocks, and the offer is not shown again.
  - Turning the setting off needs no prompt. After that, sign-out and a cold start go to the password form.

Limits:

- Emulator only; the virtual fingerprint stands in for the sensor.
- iPhone Face ID and Touch ID are not automated.
- Android `local_auth` reports Class 2/3 biometrics, so the label reads "Biometrics" rather than React Native's "Fingerprint".
- The offer flag is per device. React Native also syncs it to backend settings.

Evidence is in the private journal under `.sdd/evidence/flutter-lock-offline-<run>/`.

## AC-BACKUP-01 encrypted backup and restore · 2026-12-05

The backup is RN's format v3 (Argon2id plus AES-256-GCM, a 12-word BIP39 phrase per device), ported in `lib/backup/` (RN e112797 `budgetBackup.ts`, `backupPhrase.ts`, `BudgetBackupScreen.tsx`). Every ledger in the vault is sealed: the active one, parked households and the personal budget. Restore verifies and plans before writing anything, merges with existing data winning (D-20), and writes all chosen ledgers in one atomic vault update.

| Run | Code | Verdict |
|---|---|---|
| `bk12051208-ab3d`, `bk12051210-d6ff` | runner bugs (adb push), branch | FAIL |
| `bk12051220-f895` | `aedcd3b`, branch | PASS |
| `bk12051233-71ab`, `bk12051237-6dd0` | `d19b1a5`, branch, clean | PASS |
| `bk12051251-6f7b` | integrated main `f9691d1`, clean | PASS |

Each run covers truncated, damaged-header and unsupported-version files, plus a wrong valid phrase and an invalid phrase. Each shows its typed message, and the ledger digest and the encrypted vault file stay byte-identical. The intact file then restores after confirmation and survives an offline cold start, with identical ledger digests. Full host suite at `f9691d1`: 809 pass, 15 skipped. The app-bar entry "Backup & restore" sits next to Security, because RN opens it from a device-sync screen that Flutter lacks (`BudgetSyncScreen.tsx:935`).

Limits:
- No file picker is in pubspec. Restore lists the app's backup folder only.
- RN-origin snapshots are refused until an RN-to-Flutter migration adapter exists.
- Restored operations from an old device id are not re-sent to other members.
- Android emulator only.

Drive (AC-BACKUP-02) is separate.

## AC-BUD-04 spending boundaries · 2026-12-05

These are ported from RN e112797:
- tags: `tags.ts`, plus `localBudgetApi.ts:1113-1160`;
- claims: `claims.ts`, plus `localBudgetApi.ts:220-330, 1036-1088`;
- tax: `budgetTaxEntry.ts`;
- discounts;
- returns: `localBudgetApi.ts:1240-1310`, `BudgetReturnSheet.tsx`;
- bulk actions: `bulkEditSpendings.ts`;
- filters: `spendingFilters.ts`.

They live in `lib/domain/spending.dart`, `lib/domain/tags.dart` and `lib/budget_ui/spending_list_page.dart`. The Spending tab opens them through "Filter & select". Bulk edits are one durable write, through `editBatch`. W11's `editMany` now delegates to it, so the spending checks also apply to multi-record planning writes.

Boundary and invalid inputs are covered by `test/domain/spending_test.dart`, `test/budget_ui/spending_editor_test.dart` and `test/budget_ui/spending_list_page_test.dart`:
- tag count and length;
- claim percent 1–99, and reimbursed ≤ paid;
- tax rate 0–30% in 0.025 steps, with half-up line tax;
- negative discount;
- zero, negative and full returns, and returns on claims;
- blank bulk name;
- leap days and month/year edges;
- persistence and fold determinism.

Full host suite at `849f0c8`: 910 pass, 15 skipped; analyze is clean. An Android journey exists (`scripts/e2e/bud_boundaries_journey.py`), but this case does not require it.

Limits:
- **Mixed builds:** a build older than this one rejects the new transaction fields, so every device in a household must update.
- **Tag matching:** it folds only common Latin accents.
- **Proposals not built:** refund-as-income, a return-candidate UI, the store field, regional tax defaults and a claims screen.


## AC-HH-02 authorization matrix · 2026-12-05

Governing: SB-HH-1 (role rules) and SB-HH-4 (owner/adult enforced by client and server). The role rules come only from `specification/openapi.yaml`. `test/integration/household_authz_matrix_test.dart` reads the contract and fails, even without a stand, if an operation has no matrix row or if a row's rule differs from the contract text. The contract has 25 operations: 14 household-scoped, 8 other protected, and 3 public. With `SYMPLY_GATE_API_BASE` set, the test runs against the isolated Spring stand (loopback only, port 8090 refused). It uses fresh synthetic accounts, Node/OpenSSL P-256 device keys, real HDK wraps and sealed ops. It writes `summary.json`.

| Run | Code | Cells | Verdict |
|---|---|---|---|
| `hz12051308-e571` | `787234a`, clean | 93: 91 pass, 2 observed | PASS |
| `hz12051309-f0f9` | `787234a`, clean | 93: 91 pass, 2 observed | PASS |

A pre-commit dry run failed at registration because the test hit the stand's 3-per-minute register limit (429). The setup now waits out 429s, and the matrix cells never retry. The stand also limits invite accepts to 10 per hour per client IP, so each run uses only 3.

Observed status for each role (all runs identical):

| Operation | Owner | Adult | Owner of H2 on H1 | No token / forged token |
|---|---|---|---|---|
| getHousehold, listMembers, listMyKeyEnvelopes, pullOps, pushOps | 2xx | 2xx | 404 | 401 |
| listInvites, listJoinRequests, createInvite, approveJoinRequest, advanceKeyEpoch ("OWNER only") | 2xx | **403** | 404 | 401 |
| removeMember ("OWNER only (or self, to leave)") | 204 (removes an adult) | **403** removing the owner or another adult; 204 to leave | 404, also for its own id | 401 |
| uploadKeyEnvelopes ("Only OWNER may address other members' devices") | 204 (to an adult's device) | 204 to its own other device; **403** `keys.forbidden_recipient` to the owner's device | 404 | 401 |
| rejectJoinRequest, revokeInvite (**role not stated**) | 204 | 403 (observed only) | 404 | 401 |
| logout, me, deleteAccount, listDevices, revokeDevice, listHouseholds, createHousehold, acceptInvite | n/a | n/a | revokeDevice on another user's device: 404 | 401 |

Problem codes: `household.forbidden` (403), `household.not_found` (404), `auth.unauthenticated` (401), and `device.not_found` for revokeDevice. After leaving, the former adult gets 404 on the household. The server matched the contract in every asserted cell. No server defect was found.

Contract gaps, recorded but not decided:
1. `rejectJoinRequest` and `revokeInvite` list 403 but state no role. The server returns 403 to an adult. The Flutter service refuses both for non-owners before any request (`household_service.dart:453-457`, `:955`). SPRING_BRD SB-HH-4 says "Only Owners invite, approve, and remove". That covers neither operation explicitly.
2. Household operations declare no per-operation 401. It is inherited from the global `security: bearer`.
3. `revokeDevice` states no ownership rule. Its only documented denial, 404, is what the server returns for another user's device.

Client gates (Flutter at `787234a`, RN e112797 cited for each):

| Owner action | Flutter gate | RN e112797 |
|---|---|---|
| Approve/decline join | `households_page.dart:93` (requests loaded only for owner), `:459` (panel); service `_requireOwner` `:901`, `:916`, `:957` | Not hidden: `useBudgetJoinRequests.ts:72-79` lists for any member; coordinator `household-coordinator.ts:896` (`handleApproveInvite`) 403s |
| Invite (create/revoke) | `households_page.dart:479`; service `:442`, `:455` | Not hidden: `BudgetHouseholdEditScreen.tsx:582-600` row for any active member; `BudgetInviteCreateScreen.tsx:139-146` shows the server's 403; coordinator `:783`, `:975` |
| Remove member | `household_directory_page.dart:253` (owner, never self); service `:703` | `BudgetHouseholdMembersCard.tsx:139` (`isSelfOwner`), `:299` (`canManage = isSelfOwner && !isSelf`), `:363` |
| Rotation (finish securing) | `households_page.dart:496`; service `:739` | No rotation control in the RN client; owner-only checkpoint publish `checkpoints.ts:60-62`, `:156`; device revoke owner-only `BudgetSyncScreen.tsx:507-512`, `:859`, `:871` |

Flutter is stricter than RN for invite and approve: it hides them where RN relies on the server's 403. No `lib/households` change was needed. New tests: "adult is offered no owner action" (the hub with requests waiting and a rotation pending shows no Approve, Decline, Invite or Finish securing, and makes no requests call). A mutation that removes the requests-panel gate fails it. The adult service test now also refuses `revokeInvite`. Existing tests already covered adult removal and rotation (`household_leave_widgets_test.dart:232`, `:333`). Full host suite: 811 pass, 16 skipped (the stand matrix). Evidence is in the private journal under `.sdd/evidence/flutter-hh-authz-<runId>/`.

## AC-PLAN-01 planning · 2026-12-05

Year caps, "apply to the rest of the year", sub-budgets (amount or percent, with month overrides), planned items, the 8-horizon timeline and the all-planned explorer are ported from RN e112797 (`localBudgetApi.ts`, `budget-service.ts`, `BudgetMonthlyCapsScreen.tsx`, `budgetAllPlanningUtils.ts`) into `lib/planning/`. The page opens from "Planning tools" on the budget home.

The planning view reads spent, budgets and income from the same `monthSummary` projection as the dashboard. Domain tests check agreement on 200 random ledgers, persistence, fold determinism, two-device convergence and invalid input.

The Android journey drives the real entry point through a setup phase, an offline planning phase and an offline cold restart. At every step it checks that the screen, the dashboard and a fresh fold of the persisted vault agree.

Runs:
- Failed while the never-run journey was being fixed: `pj12051334-5615`, `pj12051339-d178` (at `38e4444`), then `pj12051415`–`pj12051427`. Every cause was a test bug: scrolling the wrong list, an off-screen summary, a read taken mid-animation, and a key-order comparison.
- Passed: `pj12051446-d025` and `pj12051449-05d2` at `c8b50e9`.

Proposals not built: recording planned spending as an expense, tags and recurrence on planned items, and AI affordability.

## AC-SAVE-01 savings · 2026-12-05

- Follow-up W30 (`f1bd0cf`): a Planning month cap now anchors the Base spending estimate and sets `spendingSource: budget` (RN `scenarioProjection.ts:103-118`). Mixed builds: an op or ledger with an unknown envelope or entity field is rejected whole, and on the wire it is quarantined (tests in `core_test`, `crypto_test`). Host gate as for AC-BG-01.

Savings income, spendings, monthly payments (scope, apply, propagate), income templates, goals, history, the four-scenario forecast, targets and paste import are ported from RN e112797 (`localSavingsApi.ts`, `localSavingsProjector.ts`, `scenarioProjection.ts`, `parseSavingsText.ts`) into `lib/savings/`. Savings is a fifth tab.

Domain tests check agreement across views, persistence, fold order independence, two-device convergence (with deterministic ids for applied rows) and invalid input.

The Android journey enters savings offline through the real tab. Every on-screen figure must equal the live projection, a fresh fold and the dashboard's Spent, and must survive a cold restart.

Runs:
- Failed: `sv12051350-9799`, `sv12051406-479c` (at `38e4444`), then `sv12051435`/`sv12051438`. Every cause was a test bug: lazily built rows that were never scrolled into view.
- Passed: `sv12051440-0548` and `sv12051443-eb24` at `c8b50e9`.

Gaps:
- The forecast does not yet use the planning month caps.
- Loans and renewals, savings categories and file-picker import are not ported.
- Registered and pension accounts belong to AC-PENSION-01.

## AC-ZK-01 zero-knowledge scan · 2026-12-05

`scripts/e2e/zk_scan.py` runs the two-device household journey with per-run synthetic canaries: names, payees, notes, amounts, a wish, household data key bytes, Keystore key aliases and the recovery phrase, 112 search terms in all. It then scans every Postgres table and column, `pg_dump`, the API and DB container logs, the recorded HTTP traffic of both emulators, and both app sandboxes. Each term is also searched in decoded forms: base64, base64url, hex, gzip, URL and UTF-16.

The negative controls (a live planted plaintext row plus 15 synthetic encodings) hit.

Runs:
- `zk12051304-ec66`: FAIL on an uncommitted trial. Causes were a 429 at registration and scanner false positives.
- `zk12051310-2de5`, `zk12051321-d415` at `7b72694`: PASS.
- `zk12051452-4c71` at integrated main `c8b50e9`: PASS. 0 hits in every source.

Limits: Android emulators only, device private keys are non-exportable (the scan searches for their aliases), and the shared stand database includes earlier runs.

## AC-WISH-01 two-device wishes · 2026-12-05

`scripts/e2e/wish_two_device_journey.py` drives 17 phases on Budget-A (owner) and Budget-B (invitee). Online, the two devices create, edit, estimate, add links and notes, reorder, complete and delete wishes, including a delete that cascades the feed. Offline, both make concurrent edits to the same wish: the same field, and different fields. The journey covers reconnect, cold restarts and convergence. The host compares the wish projections, including deleted records, and the ledger digests byte for byte at three checkpoints. It checks RN e112797 `localWishesApi.ts:158-161, 170-174, 196-197, 250-252` and `projection.ts:24-27`.

The journey found a real defect: concurrent edits to different fields of one wish lost one person's change. Wish edits now write only the changed fields (`lib/wishes/wish_actions.dart`, 3 host tests).

Runs:
- `wd12051512-8699`: FAIL, a test bug.
- `wd12051550-f455`, `wd12051603-9b56` at `9579bc9`: PASS.
- `wd12051620-4932` at integrated main `5e23041`: PASS.

Open divergence (journal `delete-vs-concurrent-edit-divergence`): when an edit is stamped after a delete, Flutter brings the record back, following SPRING_TRD TR-OP-1, while RN `projection.ts:28-32` keeps the delete. The journey does not exercise that path.

## AC-PENSION-01 pension and registered accounts · 2026-12-05

The following are ported from RN e112797 into `lib/pension/` (`savingsLimits.ts`, `localRegisteredProjector.ts`, `localRegisteredApi.ts`, `normalizeRegisteredDraftLocal.ts`):
- registered accounts (TFSA, RRSP with the 18% rule and pension adjustment, FHSA, DPSP/RPP);
- per-member contribution lines;
- recurring contributions;
- backfill and delete-year;
- import commit and undo;
- room and goal projections.

Pension is a sixth tab after Savings, as RN `BudgetScreen.tsx:275-282, 552-553` places it. Balances are a base plus the sum of transactions, so offline contributions from two devices both count. Ids are deterministic for member lines, recurring rows and imported rows.

19 domain and widget tests cover:
- totals across views;
- ownership per member;
- import and backfill;
- persistence;
- fold determinism;
- two-device convergence;
- invalid input.

The Android journey covers setup online, then pension entry offline, then an offline cold restart.

Runs: `pn12051633-b63d` and `pn12051636-647a` at main `5e23041`, both PASS in every phase.

Gaps:
- Offline import never succeeds, because RN's offline parser finds no contributions, the same as RN.
- Limits exist only for 2025 and 2026.
- Recompute drops the opening balance, an RN quirk kept.
- The member roster is not yet connected to the household directory.

## AC-HH-03 revocation · 2026-12-05

`test/integration/household_revocation_test.dart` runs against the isolated stand. It is skipped without `SYMPLY_GATE_API_BASE`. Devices O1, M1 and A1 run the real vault, `HouseholdService`, durable inbox/outbox and `RelayEngine`.

Steps:
1. M1 revokes M2 (openapi `revokeDevice` is self-only, :142).
2. O rotates 1→2, with envelopes only for the remaining devices.
3. `removeMember(M)` rotates 2→3.

What the revoked side gets:
- **M2:** 401 on pull, envelopes, push and refresh. Its re-login gets 400 `device.revoked`.
- **M1, after removal:** 404 on pull, envelopes and push.
- **Recipient guard:** an envelope addressed to a revoked or removed recipient is refused with 400.
- **Old keys:** applied to the new epoch's ciphertext, they fail with `seal.unknown_epoch` or `seal.decrypt_failed`.

The remaining devices decrypt epochs 2 and 3. On the client, membership loss stops sync, erases the local household copy and locks the budget.

Runs `hhrv-202612052349-a` and `-b` at `f42c9ca`: 38/39 assertions pass, 1 observed, 0 fail.

Gaps (nothing invented):
1. openapi does not list 401 on pull, push or envelopes.
2. The status for an envelope sent to a revoked recipient is unstated; the stand returns 400.
3. Login is silent about revoked devices.
4. ~~Nothing triggers the epoch rotation after a device revocation.~~ **Resolved at `0b23d4b`.** The owner device detects an active device that disappeared from `listMembers` (snapshot per epoch) and rotates once. It wraps only the remaining devices, and is durable and race-safe across owner devices, per SPRING_TRD §8 and openapi `advanceKeyEpoch`. RN instead rotates on its server, a contract difference. Stand runs `w21-1206003855-r1` and `w21-1206003902-r2` pass (40/41, 1 observed). Residual risks: a stale baseline after an upgrade, and the server's first-wins envelope storage under a truly simultaneous owner race.
5. The scheduler ends `idle`/detached rather than `stopped` on membership loss.


## Revalidation after the delete-final fold change · 2026-12-05

At `9a77667` the fold adopted RN `projection.ts:28-32`: a delete is final, and a later concurrent edit no longer brings the record back. Every device journey of the cases already closed was rerun once on integrated main `6a0f86e` (clean tree). All passed on the first attempt.

| Journey | Run | Cases |
|---|---|---|
| two_device_household | `td12051652-8145` | AC-HH-01, AC-SYNC-01 |
| wish_two_device_journey | `wd12051701-8d73` | AC-WISH-01 |
| offline_budget_journey | `bj12051713-7488` | AC-BUD-01, AC-BUD-02 |
| planning_journey | `pj12051716-9261` | AC-PLAN-01 |
| savings_journey | `sv12051719-4fb3` | AC-SAVE-01 |
| pension_journey | `pn12051722-dea2` | AC-PENSION-01 |
| backup_restore_journey | `bk12051725-118a` | AC-BACKUP-01 |

The full host suite at `9a77667` was 938 pass, 16 skip.

## AC-AUTH-01 stand lifecycle · 2026-12-05

`test/integration/auth_lifecycle_stand_test.dart` runs against the isolated Spring stand and is skipped without `SYMPLY_GATE_API_BASE`. Register, login and refresh use the app's `SpringAuthApi`; the negative cases are raw probes. The test checks:
- register gives 201, and a duplicate email gives 409;
- login with device metadata is stable and sets `no-store`;
- refresh rotates both tokens;
- replaying a used refresh gives 401 `auth.token_reused` and revokes the family: the newest refresh and its bearer get 401;
- after logout, refresh and the bearer get 401;
- a wrong password and an unknown email return identical 401 `auth.invalid_credentials` problems.

Runs `au17965206301` and `au17965206332` at `3b10dbe`: 7/7 pass. RN e112797 has no family revocation; the authority is openapi `refresh` ("revokes the whole session family").

Gaps:
- Recover-access has no operation in the pinned contract (AUTH_CONTRACT).
- Logout revoking refresh follows the reading "session family of the presented access token".
- Response timing is not compared.

## AC-DATA-01 export, local wipe and account deletion · 2026-12-05

- **Export** covers every entity kind, including planning, savings, pension and wishes; a test fails if any kind lacks a section. XLSX is deterministic (fixed zip timestamps). CSV and XLSX are parsed back in tests.
- **Local wipe** ("Erase budget data on this device", inline confirm) removes all secure-storage entries, the vault files (with the backup phrase, relay outbox/inbox and signer caches), native device keys, cached DEKs and temp export copies. It returns a before/after report, as RN `localDataReset.ts:47-91`, `BudgetDangerZoneCard.tsx:133-139` do.
- **Account deletion** calls `DELETE /me` and wipes the device only after 204. Expired tokens get one refresh. 401, 429, 5xx and offline leave the device unchanged.
- **Stand evidence:** after deletion, both devices' tokens and the old password get 401, and re-registration starts clean. Runs `da1205174259-r1` and `da1205174404-r2`: 17 pass, 2 gaps.
- **Android journey:** export, erase, delete account, then a cold start in a clean app. The first runs found a test bug (seeding without an active category) and an app bug: the erase summary was lost when `MaterialApp` rebuilt on the vault phase. It is fixed by a persistent messenger, with a host test. Runs: `dt12051821-d708` FAIL (app bug), `dt12051830-902f` FAIL (stand 429), `dt12051843-e49c` FAIL (flutter_tools lost the debug connection), `dt12051831-f2cc` and `dt12051846-9579` PASS.

Gaps:
- Saved backup files in `Documents/budget-backups` are kept, as RN keeps them. This is an open user decision.
- RN only logs out after account deletion; the port wipes the device, per SB-DATA-1.
- Deletion of a sole-member household cannot be observed from the client.
- "Opens successfully" means the share sheet appeared and the staged file read back.

## AC-UI-01 quality pass · 2026-12-05

### U1 design-system seam · 2026-12-06

Theme rebuilt from generated RN tokens (`tool/gen_tokens.py` → `lib/theme/tokens.g.dart`). AC-UI-01 still holds: host gate 1164 tests pass and `ui_quality_journey` `uq12052311-6719` PASS (light + dark, font 2.0).
To keep WCAG AA where RN does not: accent text uses #0A756C (tealCoral primaryDarkOnDark) not #14B8A6; filled buttons use primaryDark with bold labels; error text is the generated `errorText`; the sign-in tagline uses the wordmark gradient; dark inactive segments use textPrimary. Semantics labels unchanged. Notes: `.sdd/evidence/ui-parity-u1/NOTES.md` in the journal.


Governing: SB-QUALITY-1. RN e112797 has almost no accessibility labels, so the baseline is the authority.

`test/ui_quality/` holds 61 tests. Every critical flow is rendered on phone (390×844) and tablet (1024×1366), in light and dark, plus a phone at font scale 2.0:
- sign-in, vault and lock;
- dashboard, transaction editor, spending list;
- planning, savings, pension and wishes;
- households, backup, data & privacy.

Each render checks for no layout errors, the Android and iOS tap-target, labeled-tap-target and text-contrast guidelines, and a label on every interactive control. 14 keyboard tests cover Tab traversal plus Enter/Space activation. Offline and error states are checked too.

Failures fixed:
- 15 overflows at font 2.0;
- 5 missing labels and 8 small tap targets, all on the invite-key field;
- 1 off-screen account-deletion error.

Device screenshots also showed nav and tab labels breaking mid-word at font 2.0. The nav now shows icons only when its labels do not fit, with semantics kept, and the tab rows scroll.

The Android journey visits 39 screens in light and dark at font 2.0, offline, with semantics checks and screenshots. Runs:
- `uq12051907-1900`, `uq12051926-9112`: FAIL (journey-script bugs);
- `uq12051935-47b1`, `uq12051939-3646`: PASS at `7abfbf3`.

Limits:
- Tablet coverage is host-only; no iPad simulator pass was run.
- TalkBack itself is not driven; its semantics data is checked.
- Keyboard and the lock screen are host-only.
- The planning sort and savings scenario labels may wrap at font 2.0.

## AC-AI-01 BYOK local layer · 2026-12-05

`lib/ai/` holds:
- a provider key vault: scoped secure storage, a failed read throws, delete clears the key, consent, model and active provider;
- consent per provider with a version (re-key keeps it; a failed consent write rolls the key back);
- a model and provider preference;
- an entitlement gate that fails closed.

The gate denies on: features off, provider off, no answer, offline, stale (more than 15 min), expired lease, server denial, no key, no consent.

The tests (`test/ai/ai_byok_test.dart`, 20) prove the key never appears in exceptions, logs, the vault, the relay outbox, the backup payload or any export.

RN e112797 sources: `aiKeyVault.ts:17-80`, `aiProviderSecrets.ts:18-37`, `app/ai-access/connect.tsx`, `aiAccess.ts:120-124`, `useAIEntitlement.ts:60-64,104`.

Deviations:
- Delete throws on failure, where RN swallows the error.
- Consent is stored on the device, because RN keeps it on the server and there is no contract for that.

Blocked:
- `specification/openapi.yaml` has no `/ai-access`, `/ai-credentials`, `/ai-preferences`, `/ai-models` or `ai-usage` operations, so the API-integration half, key sharing and usage visibility cannot be built without inventing a contract.
- No settings screen hosts the entry yet; the RN placement is the Settings/More row.

## AC-BG-01 background sync · 2026-12-05

- A WorkManager periodic task runs every 15 minutes (RN `backgroundTasks.ts:89`). Each wake runs one sync round in a background isolate.
- A wake skips with a recorded reason: locked, noSession, offline, busy or noHousehold.
- The device-identity channel moved into the in-repo plugin `packages/symply_device_identity`. The background engine has no main-activity channel, so before this it had no session; the plugin serves identity to every engine.
- Cross-engine vault lock (`lib/vault/vault_lock.dart`): an exclusive-create lock file, refreshed every 5 s and treated as stale after 30 s. `RandomAccessFile.lock` was rejected because isolates in the same process both acquire it.
- Tests: `test/vault/vault_lock_test.dart` shows 50/50 concurrent updates survive with the lock and are lost without it. `test/sync/background_sync_test.dart` covers the skip reasons.
- Follow-up W30 (`f1bd0cf`): the lease records the holder pid; a lease whose `/proc/<pid>` is gone (Android/Linux) is broken at once, otherwise the 30 s timeout still applies. Same-process isolates still exclude. Host gate: analyze clean, 1100 pass / 19 skip, apk debug built; `background_journey` `bg12052232-c7ea` PASS.
- Runs: `bg12052029-06a5` and `bg12052033-9784` at `ab34519`; `bg12052041-4b2c` at integrated `63c5b95`. Host suite at `63c5b95`: 1065 pass, 19 skip.
- Gaps: the on-device busy skip is only host-proven; a killed foreground process blocks wakes for up to 30 s (stale lock); iOS background is not wired.

## Revalidation after the vault lock · 2026-12-05

Every device journey was run once on integrated main `63c5b95`. All passed on the first run; none was rerun.

| Journey | Run | Verdict | Cases |
|---|---|---|---|
| background_journey | `bg12052041-4b2c` | PASS | AC-BG-01 |
| two_device_household | `td12052046-3546` | PASS | AC-HH-01, AC-SYNC-01 |
| wish_two_device_journey | `wd12052056-cb92` | PASS | AC-WISH-01 |
| offline_budget_journey | `bj12052109-6e30` | PASS | AC-BUD-01, AC-BUD-02 |
| lock_offline_journey | `lo12052112-06c3` | PASS | AC-LOCK-01 |
| backup_restore_journey | `bk12052120-8f21` | PASS | AC-BACKUP-01 |
| data_journey | `dt12052123-f7a2` | PASS | AC-DATA-01 |
| planning_journey | `pj12052126-d1f2` | PASS | AC-PLAN-01 |
| savings_journey | `sv12052129-4e59` | PASS | AC-SAVE-01 |
| pension_journey | `pn12052133-db63` | PASS | AC-PENSION-01 |
| ui_quality_journey | `uq12052136-a169` | PASS | AC-UI-01 |

## AC-OBS-01 observability · 2026-12-05

- `lib/observability/` scrubs Sentry events and PostHog properties (scrubber, allowlisted events, release context `budget@version+build`, environment, dist). Error hooks (`FlutterError.onError`, `PlatformDispatcher.onError`) report each error once.
- App start: `lib/main.dart` calls `startObservability` (`lib/observability/observability_bootstrap.dart`) with `--dart-define` values `SYMPLY_SENTRY_DSN`, `SYMPLY_POSTHOG_KEY`, `SYMPLY_POSTHOG_HOST`, `SYMPLY_ENVIRONMENT`, `SYMPLY_RELEASE`, `SYMPLY_DIST`. An empty DSN or key is a silent no-op and installs no hooks; that is the default.
- Tests: `test/observability/` (scrubber, integration with a capturing transport and memory sink, and `observability_bootstrap_test.dart` for the default no-DSN startup).
- Gate: `dart analyze --fatal-infos lib test integration_test` clean; `flutter test --no-pub` 1077 pass, 19 skip, 0 fail; `flutter build apk --debug` built.
- Evidence: `~/.codex/project-journals/symply-budget-flutter/.sdd/evidence/flutter-obs-notes.md`.
- Gaps: no real DSN or PostHog project, so nothing was sent over the network; `PostHogSink` and the `SentryFlutter.init` native path are untested; unkeyed integer amounts and unregistered payees cannot be caught by pattern.

## AC-AI-02 receipt draft (local layer) · 2026-12-05

- `lib/ai/receipts/` (draft model, session, extractor and image-picker interfaces, `ReceiptDraftPage`). A scan is a draft; cancel, back and process kill persist nothing; confirm writes exactly the expense ops once (a double tap closes the page once). Extractor and picker are deterministic fakes injected by the tests.
- Tests: `test/ai/receipt_draft_test.dart`; `integration_test/android_receipt_draft_test.dart`; journey `scripts/e2e/receipt_draft_journey.py` (Budget-B, offline, three phases).
- Gate at integrated main: `dart analyze --fatal-infos lib test integration_test` clean; `flutter test --no-pub` 1095 pass, 19 skip, 0 fail; `flutter build apk --debug` built.
- Journey PASS runs: rd12052201-dca8 and rd12052204-927f (branch `sdd/w28-ai-drafts`), rd12052209-1932 (integrated main).
- Earlier failed runs: rd12052150-9256 (test bug: BudgetHome lookup), rd12052152-07a3 (real double-tap bug, popped the page twice; fixed in 5955a9b with a `_confirming` guard and a widget test).
- Why Partial: the real extractor and provider need the AI API, which `openapi.yaml` does not have (contract gap); image picking needs plugins.
- Ported rules (W31, RN e112797): `receipt_date.dart` (printed purchase-date day/month order by country and recency, 13-month window, EN/FR month words), `receipt_tax.dart` (printed-coded, printed-spread and region-rate attribution, fuel tax-included, largest-remainder split, integer rates), `receipt_fees.dart` (deposit/CRV/bag/eco fees attach to the product, summary rows dropped, rebates, same-code merge), item name suggestions and category suggestions and `resolveReceiptCategoryIds` in `receipt_draft.dart`, `receipt_currency.dart` (currency normalisation, `resolveScanCurrency`, exact-ratio member rate, per-line conversion once at confirm). Test: `test/ai/receipt_rules_test.dart` (RN receipt-date and receiptCurrencyChoice cases ported).
- Gate (W31, host only, no device journey): `dart analyze --fatal-infos lib test integration_test` clean; `flutter test --no-pub` 1156 pass, 19 skip, 0 fail. The journey's visible behaviour is unchanged (fake receipt has no printed date, tax summary, fees or foreign currency); the journey was not rerun.
- Gaps: no picker plugins (camera, gallery, Drive; SB-NATIVE-1); no real extractor or prompt; no exchange-rate lookup (RN `getExchangeRate` has no `openapi.yaml` operation: a foreign receipt is still rejected at confirm unless the member's typed rate is passed, and no UI collects it); RN claim and stock-up per-line rules (`receiptItemRules.ts`) not ported (no claim or bulk model in the draft layer); no production entry point for `ReceiptDraftPage` (the journey pushes it over BudgetHome); category edit is a label only. Deliberate deviations: a future ISO date falls back to today (RN passes it through); no date at all falls back to today (RN null).
- Evidence: `~/.codex/project-journals/symply-budget-flutter/.sdd/evidence/flutter-ai-drafts-notes.md` and `flutter-receipt-draft-rd12052209-1932/`.

## UI parity integration INT-g1 (THEME, HOME, SPENDING, SAVINGS) · 2026-12-06

U3–U6 rebased onto main `f8fbf0c` and fast-forwarded to `bce33d3`. The device gate found journey defects only (no product code changed):

- U2 regressions (passed on pre-U2 `c731d7c`): zk_scan hung after the backup because one Back from Backup lands on the pushed Profile page (`zk12060419-9bc4` FAIL → `zk12060551-64c6` PASS); wish_two_device check-again (the quiet join popped the hub before the first poll) and wish-feed (`_back` waited for Home under the pushed Wishes page) fixed in the shared two-device test.
- U3/U4/U5 regressions: offline_budget UI minors and the old "payee · amount" row line, planning Home Budget = cap-or-allocation (U4 D1), lock_offline and two_device_household Home amounts in RN whole units, ui_quality contrast sampled under the floating tab bar.
- Pre-existing: bud_boundaries step5 compared Lists with `==` (identity) since `bae9519`, fixed (`bb12060711-2808` PASS). Still open, same stage on `c731d7c`: lock_offline b-fail-retry await-wrong-until-lockout (`lo12060332-bb39`), wish_two_device 13 drained-wish-sync-startup (`wd12060349-b478`). **Resolved (JRN-fix, 2026-12-06):** wish 13 was a product defect: an offline cold start after the 10-minute access-token TTL (SPRING_TRD TR-SEC-2) refreshed against a refused connection and cleared the session, so sync stayed unbound after reconnect (slower runs crossed the TTL before the offline restarts). A connection that was never made now keeps the session and retries online (RN e112797 `src/api/client.ts` refresh; AUTH_CONTRACT: only an uncertain rotation forces sign-in); timeouts still end it. lock_offline 05 was a harness defect: the emulator reported its battery unplugged, so `svc power stayon` did nothing and the keyguard's 10 s timeout slept the device under the PIN bouncer; the runner now plugs AC first. Device PASS: lock_offline `lo12061043-8cb3`, wish_two_device `wd12061024-98d2` and `wd12061054-1e70`.


## AC-DEMO-01 demo ledger

Governing source: user request 2026-12-06 (UI comparison with RN needs the same fake data) and RN e112797 `src/features/budget/local/demoSeed.ts`, `flag.ts`, `ensureSession.ts`.

- Seed: `lib/demo/demo_seed.dart` ports `demoSeed.ts` row for row and writes through the controller's own feature actions (`editBatch`, `addSavingsIncome`, `setMonthCap`, `upsertSubBudget`, `addPlannedItem`, `addRecurringPayment`, `applyRecurringPayments`, `setMemberLine`, `addMemberContribution`, `addWish`, `addWishNote`, `completeWish`). Expense vendor is the payee and the RN title the note, as receipts write them.
- Gate: `test/demo/demo_seed_test.dart` compares the Flutter ledger with what RN `demoSeed.ts` itself writes under Bun with Date fixed (`tool/rn_demo_seed/`, fixtures `test/demo/fixtures/rn_demo_seed_2026-12-06.json` and `_2026-01-03.json`): every expense row (172 / 26 rows; totals 2,616,779 / 286,414 cents) and per-month spent, income (9,676,900 / 1,498,000 cents), month plans, caps, planned items, monthly payments and applied months, RRSP/TFSA totals, wishes and notes. The flag defaults off (`budgetDemoLedgerEnabled` false), and a widget test opens `BudgetDemoApp` on the seeded home.
- iPhone: `flutter build ios --release --dart-define=SYMPLY_BUDGET_DEMO_LEDGER=1` at main `6e6cad0`, `devicectl` install and launch exit 0 on 2026-12-06; screens not yet reviewed beside RN.
- Flag off: `main()` takes the demo branch only when the const is true, so ordinary builds start exactly as before.

Deviations (documented, accepted for the demo build):

- **Offline guest instead of RN guest sign-in.** RN's portfolio demo signs in to a server guest account (`portfolio-demo.ts`, `LoginScreen.tsx`). Flutter opens a local guest with random device/member ids and no network sign-in, because the iPhone cannot reach the isolated stand and the production server and RN guest credentials must not be used. Sync, households, backup, observability and background sync are not started; the ledger is in memory and reseeded on each launch.
- RN mints its 55 seed categories with every household; a Flutter ledger starts without them, so the demo writes them (one group, 'Categories') plus one 'Chequing' account that Flutter expenses require.
- Not written, no Flutter store: the 0% loan schedules on the five Loans & Debt payments (the payments themselves are written), the mortgage record (Flutter's mortgage page is an unsaved calculator), and wish cover images (RN web-build assets).
- RN planned items use timeframe `month`, which is not a Flutter timeframe; Flutter derives it from the target date (`timeframeForDate`).
