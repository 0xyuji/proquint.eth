# Gasgolf branch — Solc-only review (2026-11-30)

Baseline: `b2225c2` (`main` before branching), `profile.default`, Solc 0.8.38,
`via_ir = true`, optimizer runs 200, `isolate = true`. Commands:

```sh
forge test --gas-report --match-contract TransferTest
forge test --gas-report --match-contract LifecycleTest
forge build -q
forge test -q
```

The contract is still research-only. These reports mix hot and exceptional paths;
min/median/max are *not* automatically comparable if a test set changes. Never use
Solar numbers as production evidence. Do not hardcode storage slots or reconstruct
the packed `Token` slot by hand. The prior controlled comparisons and burned
shared-tail/assembly experiments remain in [`2026-11-23.md`](2026-11-23.md).

| Baseline operation (TransferTest report) | min | median | max | calls |
| --- | ---: | ---: | ---: | ---: |
| `register` | 90,204 | 90,204 | 90,204 | 22 |
| `registerTo` | 70,901 | 71,091 | 71,091 | 7 |
| `transferFrom` | 24,525 | 27,257 | 65,775 | 13 |
| `safeTransferFrom` | 25,126 | 63,864 | 97,612 | 5 |

Baseline deployed `Proquint`: 16,206 runtime bytes; 3,581,777 gas
(TransferTest report). LifecycleTest reports `commit` 47,033 maximum,
`renew` 36,345 maximum, `burn` 44,063 maximum and (historical, now
removed) `cleanReserve` 44,767 maximum. Fresh registrations differ from the November ledger
because the shared commitment function and other changes landed in the
branch baseline; do not present cross-revision deltas as an isolated win.

## Controlled experiment: load `Token` to memory in transfer — burned

Replace two field reads in `transferFrom` with:
`Token memory current = _token[tokenId]`, then read `current.owner` and
`current.expiry`. No other source changes, same test set and compiler.
31 `TransferTest` cases passed.

| Measurement | Baseline | Memory copy | Delta |
| --- | ---: | ---: | ---: |
| `transferFrom` max | 65,775 | 65,761 | −14 |
| `transferFrom` min | 24,525 | 24,680 | +155 |
| `Proquint` runtime | 16,206 | 16,226 | +20 bytes |
| Deployment | 3,581,777 | 3,586,214 | +4,437 gas |

The memory copy is not a clear improvement, particularly for cheaper
revert paths and bytecode. Reverted the narrow edit; do not retry it without
a new compiler or a different access pattern. Aggregate median shifts with
path distribution, so it is not used as an acceptance criterion.

## Design boundaries before more golf

| Area | Preserve / decision |
| --- | --- |
| `Config` | Packed typed `Token` and `Account`; `MAX_IDS` and tombstones are structural. The reserve-acceptance flag was removed by a later policy decision; this dated baseline predates it. |
| `Registry` | Effective `expiry(bytes4)` and raw `expiry(uint256)` differ; phase boundaries, primary lock, resolver fallback, and owner validation must remain aligned. Repeated setter calls are intentional idempotency. |
| `Registrar` | All three guarded registration paths consume the same recipient-bound commitment; no availability/reclaim price seam may change. Paid renewal is permissionless; no `noBatching` on `renew`. Premium is self-only by signature. Burns must not bypass the premium window. |
| `ERC721` | Receiver-side fee subtracts from raw expiry, self-transfer reverts, and approvals clear on successful transfers. Preserve callback rollback and the live-name gate. Typed writes are a deliberate gas/readability tradeoff. |
| `Proquint`, utils | Metadata generator external call may fail; identifier bit order is an unresolved format decision. Do not make encode/decode changes for gas alone. |
| `NodeIndex`, `Resolver` | Indexing is optional. Records persist through transfer; stale approvals/delegates can revive. Epoch-scoping is an adapter redesign, not an implicit core optimization. |
| Stake/bridge | Research sidecars only. No core policy coupling, privileged renewal or bridge hooks. |

Next reproducible targets: isolate *one* registration hot-path expression or
one view-path branch at a time; quote source-level change, successful/revert
gas, runtime and deployment cost, and run the full suite. No experiment may
change refund liabilities, consent, primary assignment or availability to
claim a gas reduction. See [`../economics/reserve-refund-decision.md`](../economics/reserve-refund-decision.md)
for open economic decisions.

## Later policy changes — reserve consent removal, self-only premium, burn refund

These are **not** semantics-preserving gas optimizations. `registerTo` allows
unsolicited deliveries; `registerPremium(bytes32)` is self-only; `burn` pays a
best-effort refund and leaves a zero-owner back-dated record for the 15-day wait + 65-day
premium. `Account` still fits one slot, so removing its bool does not remove a storage slot.

Under the same Solc 0.8.38 profile and `TransferTest` report:

| Metric | Before (`b2225c2`) | After |
| --- | ---: | ---: |
| `register` | 90,160 | 90,474 |
| `transferFrom` max | 65,775 | 66,017 |
| `Proquint` runtime | 15,930 bytes | 16,593 bytes |
| Deployment | 3,522,360 | 3,665,685 gas |

The reject path adds bytecode and one stored record, but the hot registration path is
essentially unchanged. Do **not** compare reserve-registration medians across the consent
policy change. The refund is balance-funded (no escrow); an earlier withdrawal can underfund it.

## Removal of stale permissionless cleanup

The `cleanReserve` entry point had survived the removal of the old inbox design.
After deleting it (including interface/ABI) and keeping holder burn plus same-ID
re-registration reclaim, the **same `TransferTest` gas-report profile** reads:

| Metric | Before removal | After removal |
| --- | ---: | ---: |
| `register` | 90,474 | 90,452 |
| `transferFrom` max | 66,017 | 66,017 |
| `Proquint` runtime | 16,593 bytes | 16,297 bytes |
| Deployment | 3,665,685 gas | 3,601,701 gas |

This is a scope/lifecycle policy removal, **not** a semantics-preserving gas
optimization. Old gas records still mention the deleted path as historical data.
