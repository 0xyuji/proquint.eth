# Scope options — minimal core vs external stake sidecar

**Status: decided and implemented.** The core is minimal and has **zero** add-on coupling; the
stake/reputation layer is an external plain-ETH sidecar (`src/stake/ReputationStake.sol`) and ENS node
lookups live in the optional `src/NodeIndex.sol` adapter. This document records what shipped and what
stayed out, with measured costs where they exist. Design map:
[`design.md`](design.md); research gates: [`design-review.md`](design-review.md); gas:
[`gas.md`](gas.md); sidecar spec: [`stake.md`](stake.md).

## 1. The three scope tiers

| | **A — Minimal core** (shipped) | **B — Core + external stake sidecar** (shipped as `ReputationStake`) | **C — Heavy add-ons** (out) |
| --- | --- | --- | --- |
| Contents | names/ownership, lifecycle, pricing, commit-reveal, renew, burns, resolver pointers, bridge | A + optional external contract holding plain-ETH credit per ID; staked registration + permissionless auto-pay + weight/reputation | B + premium sharing, yield (stETH/rETH/Aave), L2 stake mirror, financialized positions |
| Enforced coupling | none | **none** — sidecar calls the already-permissionless `registerReserve` / `renew`; core stores no pointer, executes no hook | more core knowledge of yield/backends |
| Disabled-feature cost | 0 | 0 in the core (not deployed together) | grows with each backend |
| Attack surface | core + bridge | core + bridge + sidecar state (depositor-bound credit); no external asset, no oracle | + oracle/backend/strategy surface |
| Gas evidence | `register` 90,313 (2-slot storage floor ≈ 44.2k); `renew` ~30.7k; `transferFrom` ~34.3k | deposit ≈ 1 SSTORE + event (~25–45k est.), auto-pay ≈ `renew` + 1 SSTORE (~30–35k est.); no A/B measurement recorded | untested |
| Ops | deploy core (+bridge) | + deploy the sidecar (no wiring, no whitelist); dapp reads its events/views | + backend whitelists, keepers, monitoring |

Verdict: **A is the product; B is an optional, decoupled sidecar, not part of the core claim; C is
out of scope for v1** (every C item is either unevidenced or complexity without a buyer).

## 2. Placement: what was considered and what was chosen

| Placement | Core hooks | Entitlement | Cost when disabled | Verdict |
| --- | --- | --- | --- | --- |
| **P1 — attached stETH vault** (former design, removed) | `claim` on 3 register reclaims + `rejectReserve` + `cleanReserve`; `payRenewal` in `renew` | stake rides transfers; `pendingPayee` pins a failed release | ~5 × 2.1k SLOADs on reclaim/burn, 2.1k on owner renew | correct but most coupled; deleted |
| **P2 — one hook (renew only)** | `payRenewal` in `renew` only; depositor-sticky credit | depositor keeps credit regardless of sale | ~2.1k on owner renew only | superseded by P4: the hook is unnecessary |
| **P3 — fully external, stETH → ETH conversion** | none | wrapper must convert stETH to ETH before `renew{value}` | 0 | rejected: Lido withdrawal is queued, DEX swaps add slippage/oracle/venue risk |
| **P4 — plain ETH credit, fully external** (**chosen, implemented**) | **none** — `renew` is permissionless, so the sidecar calls `proquint.renew{value: price}(input)` itself | prepaid ETH per ID in the sidecar; the sidecar checks `ownerOfId(id) == creditOwner` before paying | **0** | **best simple self-paying option**: no Lido, no shares/rounding, no core coupling, no yield |

The stETH module's recorded gas (`deposit` 172.7k dominated by Lido `submit`, `payRenewal` 71.5k,
`claim` 72.6k; code now deleted, so unverifiable) is why P4 was preferred: the external asset
dependency bought no correctness, only
yield whose coverage was unproven (Q2).

## 2b. Where the node index and reputation live

See [`core-boundary.md`](core-boundary.md): the core is bytes4-only (`_idsByNode`/node APIs removed),
ENS node lookups run through the permissionless `NodeIndex` adapter (**implemented**,
`src/NodeIndex.sol`, wired into `UniversalResolver` by the deploy script), and
reputation/auto-pay runs as the external `ReputationStake` sidecar (**implemented**). The node removal
is what produced the measured `register` saving: **90,313** (was 113,156) at a **2-slot** storage
floor. The adapter's one-time ~22k `index` write is opt-in and permissionless.

## 3. Recommendation (as shipped)

1. **Ship A.** The core's value (names, pricing, lifecycle, bridge) requires no stake code.
2. **Keep B out of the core claim.** It is optional, has no core hooks, and ships as one extra
   deployment.
3. **Self-payment uses P4**: plain-ETH credit in the sidecar, spending the core's public quotes and
   permissionless `renew`. No `Config.stakeVault`, no claim/draw sites, no Lido dependency; the
   cost is yield, not correctness.
4. **Do not adopt C** until Q1–Q3 produce evidence; none of it has a measured user.

## 4. What is removed / deferred

- **Removed from the tree:** `StakeVault`/`IStakeVault`, core stake hooks (`Config.stakeVault`,
  `setStakeVault`, the 5 claim/draw sites), `pendingPayee` entitlement, and the stETH test suites
  (unit, edge, invariant, fork). The core is back to zero add-on coupling.
- Inbox / reserve delivery machinery — already gone; keep it gone.
- `autoRenew` — not built; `renewWithStake` is permissionless, so keepers need no protocol code.
- Premium sharing to the previous owner — deferred (needs a split policy and a payout path).
- **Yield variant (stETH/rETH/Aave)** — archived as an option inside the sidecar; needs an ETH exit
  path and an evidenced yield case (Q2). Not v1.
- L2 stake mirroring, financialized stake positions, refundable/multi-ID credit — deferred/rejected.
- Upgradeable registrar — measured but deferred; alpha = redeploy + record copy.
- Batched `register` reveals — proposal only, needs a security review.

## 5. What to add (evidence-gated, cheap)

- **Admin surface decision** — timelock or renounce for `setDefaultResolver` / `withdraw`; currently
  instant single-owner.
- **Bridge lifecycle fork test** — lapse/reclaim/burn while relaying (Q7).
- **Resolver record policy** — clear or persist across re-registration (explicit decision).
- **Core invariant extension** — re-registration/premium/multi-actor paths in the random walk.
- **ENS node-write migration note** — node reads go through `NodeIndex`; integrators using node
  setters must move to the id setters.
- **Research data** — Q1 pricing simulation, Q2 stake longevity (now: "does prepaid credit get
  topped up / does a yield variant ever pay?"), Q3 commit-reveal MEV — the blockers before the
  "research phase" is complete.

## 6. Decision table

| Decision | Choice | Gate |
| --- | --- | --- |
| Core scope | A (minimal) | shipped |
| Node/ENS surface | bytes4-only core + permissionless `NodeIndex` adapter (reads); id-based writes | shipped |
| Stake inclusion | B, external P4 sidecar (plain ETH) | shipped; yield variant gated on Q2 |
| Heavy add-ons | out | evidence + a user for each |
| Admin model | timelock or renounce | G2 (security) |
| Migration | redeploy + record copy | Q4 rehearsal |
