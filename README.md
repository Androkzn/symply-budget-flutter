# Symply Budget — Flutter implementation

Second independent implementation of the Symply Budget product contract.

This project is specification-first: requirements, API contracts, local-first invariants, acceptance cases and CI gates are the source of truth. Flutter is the target UI/runtime; the existing React Native and Ionic applications are behavioral references only.

## Scope baseline

- 37 product requirements and 29 shared acceptance cases
- offline-first financial state with encrypted local storage
- deterministic sync/convergence across two devices
- contract-tested API boundary (25 operations)
- functional parity with the reference UI and workflows
- native integrations are verified by device gates, never simulated as passing

See [`docs/ACCEPTANCE_MATRIX.md`](docs/ACCEPTANCE_MATRIX.md) and [`docs/DELIVERY_PLAN.md`](docs/DELIVERY_PLAN.md).
