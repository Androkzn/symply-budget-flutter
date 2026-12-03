# Flutter delivery plan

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
