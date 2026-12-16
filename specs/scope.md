# Scope — core namespace R&D

## Hypothesis

Canonical `bytes4` identifiers as ERC-721 names with pronounceable labels, one primary per address,
paid renewal, expiry, and resolver pointers. Not ENS, not a deployment-ready protocol; the format
draft is [`../docs/ERC.md`](../docs/ERC.md).

## Active scope

1. canonical ID/label behavior, normalization, and twin-ID reservation;
2. ownership, primary/reserve, transfer, expiry, grace, premium, reclaim, burn;
3. commit-reveal/PoW registration and `noBatching` on registration-side calls;
4. exponential pricing, marginal paid renewal by anyone, premium, transfer fee, refund quote;
5. lifecycle/accounting/pricing invariants and semantics-preserving gas work;
6. optional resolver pointer and `NodeIndex` format adapter.

Economic mechanisms add friction; they are not proof of personhood or Sybil resistance.

## Out of scope / deferred

- Stake/permanent purchase, auto-renew, yield, reputation: optional external sidecar only.
- Bridge/L2 authority topology: optional external mirror experiment only; no core hooks.
- Privacy/ZK, governance, voting, ENS protocol integration, deployment claims.
- Any lifecycle/economics change requires a new immutable deployment; no state import.

## Open R&D questions

- pricing sensitivity: base rent, exponential prepay, premium curve, PoW, transfer fee, address splitting;
- sponsored renewal of abandoned names and cap/griefing limits;
- format bit-order decision before claiming ERC-style conformance;
- resolver ownership/epoch semantics and stale-record behavior;
- adversarial callback/ordering tests; external review before any deployment claim.
