# Acceptance matrix

The matrix is intentionally small at project start and expands to all 29 shared cases before feature completion. No row is considered passed without evidence from the named test layer.

| ID | Expected outcome | Evidence | Gate |
|---|---|---|---|
| AC-BUD-02 | Transfer $100 changes account balances in opposite directions; spending/income totals are unchanged | Domain test + journey | Unit |
| AC-OFFLINE-01 | After offline restart, unlock and add an expense; totals update without network | Device journey | Offline |
| AC-SYNC-01 | Concurrent offline edits on two devices converge to identical state after reconnect | Two-client integration test | Sync |
| AC-AI-02 | Receipt/document extraction remains a draft until confirmation; cancel persists nothing | Integration test + journey | Integration |
| AC-ZK-01 | Server database/log scan finds no readable amounts, payees, notes, categories, keys or recovery phrases | Security integration test | Security |
| AC-WIDGET-01 | Widget and Apple Watch reflect budget changes; household/currency switch replaces stale snapshot | Signed physical-device test | Native |

## Rules

- A green unit test cannot substitute for an offline, sync, security or native gate.
- Reference UI screenshots and user journeys are evidence for parity, not implementation instructions.
- Any contract drift fails CI before UI work is merged.
