# Scope — core namespace research

This file is the scope authority for current work. Module specifications describe code that exists;
they do not make every module part of the active design.

## Product hypothesis

Proquint is research into a compact **alternative namespace** for Ethereum: canonical `bytes4`
identifiers represented as ERC-721 tokens, with pronounceable labels, one primary name per account,
paid renewal, expiry, and resolver pointers.

It is not ENS, a `.eth` subname system, proof of personhood, or a deployment-ready protocol. The
optional namehash adapter uses the same `bytes32` format for wallet and resolver compatibility
without creating an ENS protocol dependency.

## Current scope

Only the immutable naming core and the minimum compatibility boundary are active:

1. canonical ID and label behavior;
2. ownership, primary/reserve state, transfer, expiry, grace, premium, reclaim, and burns;
3. commit/reveal registration and its transaction constraint;
4. registration, renewal, premium, and transfer-fee economics (twin IDs unregisterable);
5. public pricing quotes and paid renewal by anyone;
6. storage/code-size/gas optimization that preserves those semantics;
7. lifecycle, accounting, pricing, and adversarial invariants;
8. an optional resolver pointer and `NodeIndex` format adapter.

The core remains one non-upgradeable deployment with no privileged add-on hook. It does make
explicit external interactions: ERC-721 receiver callbacks, excess-payment refunds, owner
withdrawal, and the replaceable metadata generator used by `tokenURI`. The resolver and metadata
pointers do not receive authority over ownership, lifecycle, or pricing. Any change to lifecycle or
economics requires a new deployment; no state-import path exists.

## Cost and abuse controls — not “Sybil proof”

The core raises the cost of bulk acquisition; it does not prove that one address equals one person.

| Mechanism | What it does | What it does not do |
| --- | --- | --- |
| recipient/deployment/chain-bound commit/reveal | prevents reveal theft and cross-context replay | stop many independent commitments |
| `noBatching` on `commit` and `register*` | permits at most one successful guarded call per transaction per core deployment | stop bots, bundles, many transactions, or calls to other deployments |
| configurable commit PoW (0–32 leading bits) | adds computational friction to commitments | establish unique identity or prevent storage spam |
| annual base cost + exponential prepaid terms | makes long passive lock-up progressively expensive | prevent yearly renewal of many names |
| permissionless paid renewal | proves someone returned and paid the quote; preserves the name without privileged access | prove owner activity, identity, or intent; a sponsor can renew an abandoned name |
| premium re-registration | prices early competition for lapsed names | guarantee fair allocation |
| twin IDs unregisterable (`P1 == P2`) | keeps the 65,536 symmetric labels out of the registerable supply (max `2^31 − 2^15`) | measure general name desirability or provide a separate twin market |
| receiver-side expiry fee and `MAX_IDS` | adds friction to concentration in one account | stop splitting inventory across addresses |
| paid reserve registration + balance-funded `burn` refund | makes unsolicited reserve mints costly to the sender and pays the holder a best-effort 30-day-floor quote | prevent cap spam, eliminate recipient gas cost, or guarantee a refund after the treasury withdraws |

“Sybil resistance” in this repository therefore means measurable economic friction and bounded
griefing surfaces. Claims of Sybil-proof identity require an external identity or reputation system
and are out of scope.

## Deferred composition

### Stake, auto-pay, and permanent purchase

Stake-backed or “permanent” purchase is out of current scope. A deposit cannot guarantee permanence
when renewal prices, asset value, liquidity, or sidecar solvency can change. Prepaid renewal,
keeper automation, reputation weight, yield, and buy-out designs can be separate contracts that use
public quotes and permissionless `renew`; they must not add hooks, custody, or privileged renewal
access to the core.

`src/stake/ReputationStake.sol`, `specs/deferred/stake.md`, and its tests are retained as a composability
experiment, not as the selected product or a deployment requirement.

### Ethereum and L2 topology

The same core can be researched as:

1. an Ethereum-authoritative namespace with external L2 read mirrors;
2. independent per-chain namespaces selected by chain and deployment; or
3. an application-selected canonical deployment consumed across chains.

No topology is selected yet. Ownership transport, message verification, replay/reorg handling,
staleness, conflict policy, and recovery belong in bridge adapters or mirror contracts. The core
must not know which bridge is used and must not grant a bridge renewal or registration privileges.

`block.chainid` and `address(this)` domain-separate commitments only. The canonical `bytes4` ID,
label, token ID, and namehash node contain no chain or deployment domain, so the same node can have
different owners on different deployments. Clients must select a chain/deployment explicitly; a
bridge or resolver cannot infer one canonical owner from the node alone. Forks that retain the same
chain ID and deployment address also retain the same commitment domain.

Local tests set a deterministic modern timestamp before registration; do not infer a live-chain
edge from a fresh EVM's default near-zero timestamp.

`src/bridge/**`, `specs/deferred/bridge.md`, and fork tests are retained as a one-way mirror experiment.
They are an optional later feature, not part of the current core, namespace finality, or safety
claim.

## Research order

### P0 — core design and correctness

- prove lifecycle seams, ownership/accounting invariants, and resolver-pointer hygiene;
- preserve exact encode/decode behavior until the format mismatch is deliberately resolved;
- minimize storage writes, bytecode, and hot-path gas with controlled A/B measurements;
- keep registration non-batchable while renewals remain permissionless and batchable.

### P0 — pricing and economic abuse

- test annual attendance cost against hoarding at realistic ETH prices and user demand;
- model third-party sponsorship of abandoned names; paid activity need not be owner activity;
- compare the exponential prepaid curve with flat and capped alternatives;
- test twin-ID reservation, premium start/decay, commit PoW, and transfer fee independently;
- model address splitting explicitly: per-address caps are not global concentration limits;
- report sensitivity ranges and failure conditions, not a single “Sybil-proof” score.

### P1 — compatibility

- decide original versus current `LibProquint` bit order before claiming format conformance;
- validate resolver and node-adapter behavior without adding node state to the core.

### P2 — optional composition

- choose an Ethereum/L2 authority model before further bridge design;
- revisit stake, auto-pay, or permanent-buy experiments only after core pricing is stable;
- keep privacy, identity, governance, migration, yield, and bridge policy external.

Off-chain Snapshot-style voting is only a possible future reader of ERC-721
ownership/expiry; `sqrt(balance)` would be computed outside the core, not
stored as voting power. See [`deferred/voting.md`](deferred/voting.md).

## Freeze gates

The core is not ready to freeze until:

1. pricing assumptions have explicit sensitivity and adversarial results;
2. lifecycle and accounting invariants cover every registration/reclaim/burn/transfer path;
3. the encoding/versioning decision is closed;
4. controlled gas baselines are reproducible;
5. the admin and resolver-liveness posture is decided; and
6. an external security review is complete.

Bridge and stake adoption are not core freeze gates.
