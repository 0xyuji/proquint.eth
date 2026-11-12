# Tasks — Proquint Name System

Living task list: everything done and everything outstanding. Audit artifacts live in `x-ray/`;
per-module specs in `specs/`.

**Status snapshot:** one deployment (`Proquint is Registry, Registrar, ERC721` over shared `Config`),
229 tests passing, no Solady `ERC721`, no proxy/upgradeability.

---

## Done

### Architecture
- [x] Collapse to one deployment — `Proquint is Registry, Registrar, ERC721` over a shared `Config`; no cross-contract calls, no `setRegistrar`/`setRegistry`.
- [x] Move all constants, errors, events, state mappings, and the shared ERC-173 owner into `Config`.
- [x] Hand-write a minimal, non-assembly EIP-721/EIP-165 token layer; drop the Solady `ERC721` dependency.
- [x] Split concerns: `ERC721` (transfers/approvals), `Registry` (primary/resolver/namehash), `Registrar` (business), `Proquint` (deployment/metadata), `Resolver` (records), `utils`, `bridge`.
- [x] Remove all virtuals/overrides — each function defined exactly once.
- [x] Move the shared owner to `Config` (`owner()` / `onlyOwner` / `transferOwnership`); drop `controlOwner`.

### Lifecycle / registry
- [x] Single deadline: `_expiryOf`; removed `reserveExpiry`, `_computeReserveExpiry`, `ANYONE_PERIOD`, and the reserve refund rates.
- [x] Primary = transfer lock (`setPrimary`/`clearPrimary`); reserve = owned-but-not-primary (no counter).
- [x] Mint consent gate — `registerReserve(input, to)` **and** `registerPremium(input, to)` with `to != msg.sender` require `_acceptsReserves[to]` (`setAcceptsReserves`, default off); minting to self never needs consent.
- [x] Permissionless `cleanReserve(id)` burns a fully-free reserve, so the `MAX_IDS` cap is self-healing.
- [x] Overload-free lookups — `ownerOfId`/`ownerOfNode`, `resolverOfId`/`resolverOfNode`, `setResolverForId`/`setResolverForNode` (no ABI-order dependency); client-mirrored constants are `public` on-chain.
- [x] `expiry(bytes4)` returns the effective deadline (`0` at/past `PREMIUM_END`); `_clearIfExpired` removed; each `register*` inlines one availability gate.
- [x] `NULL_ID`/`CONTROL_ID` are max-expiry tombstones; no `CONTROL_ID` branching.
- [x] `_idsByNode` deterministic, never deleted; reads validate against `_ownerOf`/`_expiryOf`.
- [x] `id` (raw) / `ID` (normalized) naming convention applied.

### Registrar / pricing
- [x] Commit-reveal (25s–25min), non-refundable 1 szabo commit fee.
- [x] Exponential pricing `(2^yrs − 1) × 365 szabo`, 5× twins; premium decays `65 ETH → 0` over 65d (no split).
- [x] `register` / `registerReserve` / `registerPremium` / `renew` / `rejectReserve` / `withdraw`.
- [x] `noBatching` tstore guard on commit/register paths.
- [x] Registration/renewal take `uint8 yrs` and compute expiry as `now + yrs·365d`.

### Token / fee
- [x] Receiver-side movement fee inline in `transferFrom` (flat 7d below 12 IDs, then 1 day/ID, capped 255d < GRACE).
- [x] `MAX_IDS = 255` balance cap enforced on registration and transfer.
- [x] Self-transfer short-circuit (no fee/balance churn).
- [x] Safe-transfer receiver check; `NonexistentToken` for unknown tokens.

### Bridge
- [x] One-way L1→L2 mirror: `BridgeManager` + adapters → `L2Bridge` + `L2Registry`.
- [x] `BridgeMessage` wire format; pluggable `IBridgeAdapter`.
- [x] Generic entry point binds `l1ChainId` as well as `l1Sender`.
- [x] **Adapter access control** — each adapter stores an immutable `manager` and `send` requires `msg.sender == manager`.
- [x] **OP Stack payload framing** — `OPStackAdapter` wraps the payload in `L2Bridge.onL1Message(bytes)`'s selector.

### Resolver
- [x] **Stale delegate fix** — `delegateSetBy[node]` scopes a delegate to its setter; `_activeDelegate` serves it only while the setter is the current owner.
- [x] **`readBatch` decode guard** — the delegate's `bytes[]` is decoded via an external self-call (`decodeBatch`) so a malformed payload is caught, and the length must match `keys.length`.
- [x] **`_getLocal` decompress guard** — `cdDecompress`/`flzDecompress` run through an external `decompress` self-call; a malformed payload falls back to the raw bytes.

### Lifecycle / views
- [x] **Half-open premium window** — `registerPremium` requires `now > expiry + GRACE`, so `renew` owns the exact boundary (no 1-second overlap).
- [x] **`phase(bytes4)` / `available(bytes4)`** — lifecycle quote views (`Free/Active/Grace/Premium/Reserved`), mirroring the live gates exactly.
- [x] **L2Registry `id != 0` guard** — `setOwner` rejects the zero id (`InvalidId`).
- [x] **Commitment domain separation** — `makeCommitment` binds `address(this)` + `block.chainid`; dapp `commitment.ts` updated to match.

### Decoder
- [x] Positional role-mask validation (rejects vowel/`-` at consonant positions); masks asserted against Solady's generated lookups.

### Review follow-ups
- [x] `UniversalResolver.setDelegate` rejects `address(this)` (`InvalidDelegate`) — no self-delegation read recursion.
- [x] `L2Registry.setOwner` rejects both L1 reserved tombstones (`0x00000000` and `0xffffffff`).
- [x] `BridgeManager.quoteBridge(id, chainId, to)` passes `to` through so a payload-sensitive adapter quotes the exact message.
- [x] Dapp `useAvailability` distinguishes an in-flight read (`loading`) from FREE (`0n`) and fixes the grace boundary to `<=`.
- [x] Dapp disables "Reject" during grace/premium (the contract reverts `Expired` there).

### Tooling / docs
- [x] Remove `pashov/skills` from `.gitmodules` and gitignore `pashov/` (kept locally).
- [x] Keep `x-ray/` and record all audit output there (`x-ray/README.md`).
- [x] Per-module specs in `specs/` (config, erc721, registry, registrar, proquint, resolver, utils, bridge) + proposals (`stake.md`, `stake-research.md`, `gas-golfing.md`).
- [x] Update `AGENTS.md`, `README.md`, `review.md`, `src/bridge/README.md`; regenerate `docs/`.
- [x] Run the Pashov 12-agent audit; record findings in `x-ray/pashov-ai-audit-report-20260917-003320.md`.

---

## To do

### P1 — pricing / consistency (all resolved; kept for history)
- [x] **#2 Renewal pricing floor** — kept by design: flooring `remaining` is an intentional *activity discount* (yearly renewals cost `≈ N·PRICE_PER_YEAR`; long-term prepayment is not discounted). Rationale recorded in `specs/registrar.md` and `Registrar.renewPriceWei`.
- [x] **Resolver/owner liveness asymmetry** — documented read-surface choice in `specs/registry.md` (reads keep working through grace; writes are blocked).
- [x] **`_resolverOf` on transfer** — kept pinned (ENS-like: the resolver travels with the name); documented in `specs/erc721.md`.
- [x] **Grace/premium 1-second overlap** — fixed: the premium window is half-open `(expiry+GRACE, expiry+GRACE+PREMIUM)`; `renew` owns the exact boundary. `phase()` mirrors it.
- [x] **L2Registry `setOwner`** — added the `id != 0` guard (`InvalidId`). The mirror stays push-only (never reset to unowned); documented in `specs/bridge.md`.

### P2 — hardening / polish
- [x] **Commitment domain separation** — `makeCommitment` binds `address(this)` + `block.chainid` (and is now `view`); the dapp's `commitment.ts` matches.
- [x] **Resolver `readBatch`** — decode via external self-call (`decodeBatch`); require `decoded.length == keys.length`.
- [x] **Resolver `_getLocal`** — decompress via the external `decompress` self-call; a malformed `cdDecompress`/`flzDecompress` payload falls back to the raw bytes.
- [x] **Phase/quote views** — added `phase(bytes4)` (`Free/Active/Grace/Premium/Reserved`) and `available(bytes4)`.
- [x] **Resolver `approval`** — owner-scoped today (dropped on transfer); auth reads the current owner, so a previous owner's approval is already inert. Optional leftover: clear stale approval storage on transfer for gas hygiene.
- [ ] **Resolver `records`** — decide whether records should be cleared on re-registration.
- [x] **Unsolicited-mint griefing** — resolved on both mint-to-others paths: `registerReserve` and `registerPremium` require the opt-in consent gate (`setAcceptsReserves`), so a balance can neither be filled with unsolicited mints nor stay permanently full of lapsed junk, and no payer can claim a name/reverse record on another address's behalf. Unsolicited ERC-721 transfers remain (standard) but cost the sender the token.
- [x] **API naming** — overloads removed: `ownerOfId` / `ownerOfNode`, `resolverOfId` / `resolverOfNode`, `setResolverForId` / `setResolverForNode`. `expiry` stays overloaded (`bytes4` effective / `uint256` raw) but is unambiguous to clients; the dapp no longer depends on ABI declaration order.
- [x] **Client-mirrored constants** — `MAX_IDS`, `FEE_FREE_COUNT`, `DEFAULT_TRANSFER_FEE` and the pricing/commit constants are `public` on-chain and declared in `PROQUINT_ABI`, so the dapp's `CONSTANTS` mirror can be verified against the source of truth.
- [ ] **Payout policy** — document who receives revenue, delayed vs immediate, and rejected-ETH behavior (events for both).
- [x] **Fuzzing (partial)** — fuzz coverage for pricing (`priceWei` formula + monotonicity, `renewPriceWei` path-independence at year boundaries) and the lifecycle (`phase`/`owner`/`available` cross-check under a fuzzed warp).
- [ ] **Fuzzing (remaining)** — full state-machine invariants and fee/premium boundary fuzz.
- [x] **Bridge fork test** — `test/fork/BridgeFork.t.sol` (skipped without `L1_RPC_URL`/`L2_RPC_URL`): real `L1CrossDomainMessenger` send + `SentMessage` framing, canonical L2 messenger predeploy auth, and the exact relayed frame applied end-to-end.

### P3 — review-pass follow-ups
- [x] **`registerPremium` commented-out write** — the dead `//_idsByNode[...]` line is replaced with a comment explaining the write is omitted (`_idsByNode` is deterministic and already set by the prior registration).
- [x] **Dapp ABI mutability** — `REGISTRAR_ABI.makeCommitment` synced to `view` (`dapp/src/libs/abi/ERC721ABI.ts`).
- [ ] **`rejectReserve` on a fully-free owned name** — the dapp renders reserve actions only while active and classifies from the effective `expiry(bytes4)` (`0` once free), so the contract's burn-in-free path is unreachable from the UI. Classify from raw `expiry(uint256)`/`ownerOf` and widen the render condition if burn-in-free should be user-reachable.
- [x] **Late-grace renewal value cliff** — documented in `specs/registrar.md` ("Renewal is anchored to `expiry`, not `now`") and asserted in `test_renew_atGraceBoundary_renewStillWorks` (forward coverage `= year − GRACE`).

---

## Open decisions
- **Bridge trust anchor** — resolved: gate the adapter to the manager (keeps `l1Sender = adapter`).
- **Renewal pricing** — resolved: keep the floor as a yearly-renewal activity discount.
- **Resolver liveness** — resolved: keep serving reads through grace; writes stay blocked.
- **Resolver records / payout policy** — still open (see P2). (API naming is done — see P2 `[x]`.)
- **Stake module (optional prepaid renewal)** — design: [`specs/stake.md`](specs/stake.md)
  (supersedes the deleted v4 yield-deposit/scope drafts). Settled:
  pricing unchanged (exponential upfront, ~365 szabo/yr marginal); **optional** stake = value
  above `price` (opt-in, never silent), one `shares[id]` slot of stETH in a standard
  `IStakeVault` helper (`deposit`/`withdraw`/`payRenewal`/`valueOf`/`lastOwner`/`claim`); the
  Registrar stays the policy layer (alpha deploy remains monolithic — see the extraction note
  below) and calls only that interface; stake = rep/weight, renewal draws from it when it covers
  the price (paid as stETH at Lido's own rate — no swap), caller pays any shortfall; withdraw
  anything (owner's money, no floor); remaining stake belongs to the last owner via permissionless
  `claim(id)` (covers the `cleanReserve` burn-without-reclaim case that v4 missed);
  `stakeVault == 0` = feature off, byte-identical behavior. Out of scope v1: fee/stake split,
  basis/yield accounting, `MIN_STAKE` floor, harvest cap, clones/factory (single shared helper),
  premium split, `autoRenew`, rETH/Aave backends (Aave only as optional treasury parking).
  Naming is canonical: claim is the only release primitive; no `ownerOfClaim`.
  **Extraction cost + research/test backlog:** [`specs/stake-research.md`](specs/stake-research.md).
  Measured coupling: Registrar references 10 shared `Config` state vars 75× (Registry 20×,
  ERC721 20×). Recommendation for v0.1 alpha: **stay monolithic** (Option 1 — zero engineering,
  reprice by redeploy + batched record-copy migration, ~20–25k gas/name); Option 2 (delegatecall
  facet) only if pricing iterates within a release cycle (~1–2 days + 40–60 tests + audit delta,
  +3–5% register gas, frozen storage layout); Option 3 (clean split with privileged mutators)
  costs ~1–2 weeks and +30–70k gas/register — avoid unless Registrar is a product boundary.
  Archive prior art (`research/tempo`, `redesign-2025-12`, pq4) recheck: `specs/stake-research.md`
  §A.5 (adopt pointer-swap pattern + liability-aware treasury; do not revive subregistries,
  inbox force-accept, broad `noBatching`, single-sig instant admin, `MAX_YEARS = 50`).
  Backlog: R1–R8 data questions (stETH behavior, gas deltas, yield stability, Lido/rETH/Aave risk,
  migration rehearsal, dapp indexing) and the unit/invariant/fork/gas test scope.
  **Core gas golfing backlog:** [`specs/gas-golfing.md`](specs/gas-golfing.md) — **Tier-1 applied**
  (`_idsByNode` only on fresh mint ~5k/reclaim; cached `_primary` ~2.2k/register; cached balances;
  transfer expiry/balance caches; `safeTransferAllETH`; `unchecked` refund; TokenURI/Resolver
  micros; Tier-2 (renew guard, resolver survives burns, bridge packing, Blockies) and Tier-3
  (packed `Token`/`Account` slots, `_totalSupply`+`_owner`) applied; lazy default-resolver write
  (`test_register` 240,191 → 218,066, −22.1k); resolver batch cache; L2 index skip. Rejected
  after measurement: packed `isPrimary` bit (net-negative for the clear-primary flow) and an
  immutable stake vault. `forge test --gas-report` medians are unreliable across mixed suites
  (reverts, differing defaults) — use controlled per-test A/B; see `gas-golfing.md`.
  **Layered gas map:** [`specs/gas-architecture.md`](specs/gas-architecture.md) — core storage
  floor is 3 cold SSTORE slots/name (~66.3k); fresh `register` 115,430; `commit` 47,080
  (biggest add-on); renew ~30.7k; transfer ~34.3k. Commitment-digest reuse applied (−132/register).
  Proposed (not implemented): allow batched `register` reveals (keep `noBatching` on `commit`) to
  save ~21k intrinsic per extra name — needs a short security review.
  **Stake module implemented:** `src/stake/StakeVault.sol` (shared stETH, per-ID shares,
  `entitledOf`/`claim`, `payRenewal`, `deposit`/`depositShares`/`withdraw`) + frozen interface
  `src/stake/IStakeVault.sol`; hooks live and opt-in (`Config.stakeVault`, `setStakeVault`, all
  try/catch). `test/Stake.t.sol` covers deposit/withdraw, funded renewal + shortfall, disabled and
  reverting-helper fallbacks, claim on burn/reclaim/`cleanReserve`, and fuzz invariants
  (round-trip, draw ≤ cap), plus adversarial regressions (paused-Lido sticky payee,
  outsider cannot spend stake, burned-record deposits rejected, rotation guards) — 20 tests. **R1/R2 closed:** `test/fork/StakeFork.t.sol` passes
  against real mainnet Lido (`L1_RPC_URL` set; skips otherwise): deposit tracks the real share
  rate, renewal draws real stETH, full-value withdrawal exits with no dust. Measured module gas
  (median): deposit 172.7k, withdraw 78.1k, claim 72.6k, payRenewal 71.5k, valueOf 10.2k;
  register stays at the no-module cost when unused. Deploy wiring opt-in via
  `STETH_ADDRESS`/`STAKE_TREASURY`; alpha migration policy in `stake-research.md` §A.4b.
  **Adversarial hardening applied:** sticky `pendingPayee` on failed claims (Lido pause),
  owner-only stake draws, live-record-only deposits, `setStakeVault` rotation guards
  (bound-to-this-deployment + old vault empty), Lido-floor-aware draw rounding with exact
  credit, `payRenewal` reentrancy guard, constructor/treasury validation, internal ID
  normalization.
  Suite 263 green.

---

## Verification
```shell
forge build
forge test          # 229 tests
forge test --gas-report
```
