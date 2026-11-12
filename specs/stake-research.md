# Stake module — Registrar extraction cost + research/test backlog

**Status: v0.1 alpha design.** Companion to [`stake.md`](stake.md). Two parts: (A) what it costs to
make the Registrar replaceable, (B) the research and test scope needed to gather data before code.

---

## A. Cost of breaking the Registrar out

### A.0 The coupling, measured

Today `Proquint is Registry, Registrar, ERC721`, one immutable deployment over `Config` storage.
Registrar references **10 shared state variables, 75 times**:

| State | Registrar refs | Registry | ERC721 |
| --- | --- | --- | --- |
| `_primary` | 16 | 4 | 1 |
| `_expiryOf` | 15 | 9 | 3 |
| `_balanceOf` | 11 | 4 | 4 |
| `_ownerOf` | 11 | 9 | 9 |
| `_resolverOf` | 6 | 3 | 3 |
| `_approvals` | 5 | 5 | 5 |
| `_idsByNode` | 4 | 3 | — |
| `_totalSupply` | 4 | 1 | 1 |
| `_acceptsReserves` | 2 | 2 | — |
| `_owner` (admin) | 1 | — | — |
| **total** | **75** | **43** | **14** |

Registrar is 360 lines / 15 functions; the shared `Config` is 143 lines. Any split must move or
expose all ten variables — that is the whole cost.

### A.1 Option 1 — stay monolithic (recommended for alpha)

- **Engineering: ~0.** No new interface, no trust boundary, no audit delta. Matches the repo's
  deliberate "no cross-contract calls between components" property.
- **Cost of change instead of upgrade:** a pricing change = deploy a new `Proquint` + migrate name
  records (`id → owner, expiry, resolver, primary`, plus `_acceptsReserves`). For alpha-scale
  supply (say ≤5k names) that is ~5k × ~20–25k gas ≈ 0.1–0.13 B gas, batchable across txs;
  commitments are ephemeral (drop them). Dapp/config/README address updates; resolver and bridge
  are separate and unchanged (bridge `registry` is immutable — redeploy the manager too).
- **Honest limitation:** no way to ship a pricing/module change without a migration; every
  migration is an event users must follow. Acceptable *because it is v0.1 alpha*.

### A.2 Option 2 — Registrar as a delegatecall facet (if updateability is a hard requirement)

Keep one address and shared storage; `Proquint` gains a fallback that routes Registrar selectors to
a replaceable implementation.

- **Engineering:** ~1–2 days refactor + ~40–60 new tests (routing, storage-layout freeze, selector
  clashes, `msg.value`, `receive()` fallback interaction) + audit scope +1 contract.
- **Gas:** +~2.6k/call (delegatecall) + ~1–2k dispatch; on a ~100–200k register that is **~3–5%**.
- **Risks:** storage layout becomes a frozen ABI (any reorder is a latent bug), selector collisions,
  one upgrade key controls pricing (governance/trust trade-off), fallback complicates `receive()`.
- **Verdict:** only if post-launch pricing iteration is expected; document the layout freeze and
  the upgrade key first.

### A.3 Option 3 — clean separate Registrar contract (most flexible, most cost)

`Proquint` exposes a `registrar` role with ~10 privileged mutators (`mint`, `reclaim`, `setExpiry`,
`setPrimary`, `adjustBalance`, …) or a narrower purpose-built interface; Registrar becomes a normal
contract calling it.

- **Engineering:** ~1–2 weeks + a substantial test rewrite; interface, auth and event surface grow
  materially.
- **Gas:** each registration/renewal becomes several external calls (~2.6k+ each) — rough
  **+30–70k gas per register**, plus repeated auth checks.
- **Risk:** privileged mutators are exactly the attack surface AGENTS.md's monolithic design
  avoids; the Registrar becomes a permanent trusted caller.
- **Verdict:** only if pricing must be a separate, frequently-replaced product surface.

### A.4 Recommendation

For v0.1 alpha: **Option 1** (stay monolithic), with a written migration policy. Adopt Option 2
only if pricing changes are expected more than once per release cycle; avoid Option 3 unless the
Registrar genuinely becomes a product boundary. The stake module already respects this: it is an
*external helper* the Registrar calls, so it never forces a Registrar split.

---

## B. Research scope — data to gather

| # | Question | Method | Data / acceptance |
| --- | --- | --- | --- |
| R1 | Does stETH behave as spec'd (`submit` returns shares, rounding, rate limit, pause)? | fork tests against mainnet Lido, 30-day window | returned shares == `getSharesByPooledEth` within rounding; rate-limit revert reproduced; `transferSharesFrom` fallback works |
| R2 | What does staking cost in gas vs the current flow? | `forge snapshot` on fork: register, renew, stake, withdraw, claim | deltas recorded; register +0 when unused; stake ≤ ~120k; renew draw ≤ +40k |
| R3 | Is `stETH` yield stable enough for "self-paying"? | sample `pooledEthByShares` over 30/90/180 days | distribution of annualized yield; share of time coverage ≥ 1 year per 0.02 ETH |
| R4 | Lido risk bounds (slash, sanity caps, bunker frequency) | Lido docs + on-chain reports | documented bound (5%/day), historical rebase series |
| R5 | Treasury parking viability | Aave v3 `aWETH` supply/withdraw on fork at varying liquidity | withdraw latency/revert rate; decision: park or hold stETH |
| R6 | rETH exit viability | `getTotalCollateral` series + burn simulations | % of time burn would revert; confirms deferral |
| R7 | Migration rehearsal (if a redeploy is ever needed) | script a record-copy migration over synthetic 1k/5k names | gas per name, batch size, total cost |
| R8 | Dapp needs for `weight(id)` | indexer query design | reads per page; shares view vs per-ID balance |

## C. Test scope (before any code is merged)

**Unit (stake helper, no core):**
- deposit/withdraw round-trip incl. shares↔ETH rounding, zero/1-wei amounts
- `submit` revert → `transferSharesFrom` fallback path
- claim after: lapse, `cleanReserve` burn, `rejectReserve`
- last-owner release before every reclaim path; newcomer never inherits
- `stakeVault == 0` disabled path (all calls revert/no-op cleanly)

**Invariant/fuzz:**
- `valueOf` monotone in shares; helper stETH balance ≥ sum of per-ID values
- draw ≤ quoted price; nothing swept implicitly
- `renew`/`register*` never revert because of the helper (helpers mocked to revert)
- no register path completes with a funded, unclaimed ID
- withdrawal never changes expiry/ownership

**Fork/integration:**
- mainnet-fork: register with stake → renew draws → shortfall paid → grace autoRenew (if kept)
- Lido pause/bunker: withdrawals blocked, renewals still work
- resolver + bridge unaffected with module enabled

**Gas snapshots:** current suite vs with-module-enabled; assert "disabled = byte-identical".

## D. To-do (ordered; each item closes with data + tests)

1. Decide Option 1 vs 2 for Registrar (A.4) — **do not start module code before this**.
2. Freeze `IStakeVault` (deposit/withdraw/payRenewal/valueOf/lastOwner/claim) in `specs/stake.md`.
3. Build helper against R1/R2 findings; run the unit + invariant suites.
4. Add `Config.stakeVault` + hooks; prove the deletion test and gas delta (R2).
5. Fork test + R3/R5 data capture; then decide treasury destination and whether `autoRenew` ships.
6. Document the migration policy for alpha (record copy + commitment drop + bridge redeploy).
