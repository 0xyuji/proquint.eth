# Gas architecture — what is core, what is layered on top

**Status: analysis + applied micro-wins.** Companion to [`gas-golfing.md`](gas-golfing.md).
Numbers are scoped per-call measurements (`forge test --match-… --gas-report`), not cross-suite
medians (those mix reverts and different test setups — see the caveat in `gas-golfing.md`).

## 1. The core (what must exist for the asset)

| Component | Responsibility | Per-name storage |
| --- | --- | --- |
| `ERC721` | ownership, approvals, transfer fee, primary lock | `Token{owner, expiry, isPrimary?}` slot |
| `Registry` | primary pointer + reserve opt-in, resolver pointer, namehash index, lifecycle views | `Account{balance, primary, accepts}` slot; `_idsByNode` slot; `_resolverOf` (lazy) |
| `Config` | constants/errors/events + the shared owner | one packed `supply+owner` slot |

**Core storage floor per name = 3 cold SSTOREs ≈ 66.3k gas**
(`_token`, `_account`, `_idsByNode`). That is the majority of a fresh registration.

Measured per-call (mainnet semantics, execution gas):

| Operation | Gas | Notes |
| --- | --- | --- |
| `register` (fresh, default resolver) | **115,430** | 66.3k storage + ~2 events + hashing/commitment delete |
| `commit` | **47,080** | one commitment slot (22.1k) + fee handling |
| `renew` (yearly draw) | ~30,700 | one token-slot write + stake path |
| `transferFrom` | ~34,300 | one token write + two account slots + approval clear |
| `rejectReserve` / `cleanReserve` | ~44.2k / 27.1k | burn: token write + account slot + supply |
| `ownerOfId` / `phase` / `available` | ~3.4k / 3.3k / 3.1k | single cold SLOAD + dispatch |
| `resolverOfId` | ~2 cold SLOADs | token slot + resolver/default |

## 2. What is layered on top (policy / optional modules)

| Layer | Where | Core tax |
| --- | --- | --- |
| Pricing, commit-reveal, premium, renew, burns | Registrar (same deployment, separable) | 0 when unused; commit is the biggest add-on (see §3) |
| Optional prepaid stake | `src/stake/` external helper | `stakeVault` SLOAD on owner renewal + claim calls only on reclaim/burn; 0 for fresh mints |
| Metadata | `TokenURI` (view) | none on-chain (called off-chain) |
| Records | `UniversalResolver` (separate contract) | none |
| L1→L2 mirror | `src/bridge/**` | none |

Design rule: **core never calls an add-on on a hot mint path**, and add-ons read the core through
narrow interfaces. The stake module follows this; the resolver and bridge already do.

## 3. Where the remaining gas actually is — and what a rethink would buy

1. **Commit-reveal is the largest add-on cost** — 47k per registration (22.1k storage + fee
   handling) plus a separate tx (~21k intrinsic). It is security policy, not asset mechanics.
   Options if this must shrink: (a) keep as is; (b) make it optional for renewals (already is —
   renew has no commit); (c) permit **batched reveals**: after separate commits, allow a
   multicall of `register` calls. Each extra name then avoids ~21k intrinsic; storage is
   unchanged. This requires relaxing `noBatching` on `register` (keep it on `commit`) and a
   short security review — the delay is already enforced per commitment, and `register` cannot
   accompany `commit` while `commit` is guarded. **Proposed, not implemented.**
2. **`_idsByNode` (22.1k/name)** is required only for the *node-based* API (`ownerOfNode`,
   ENSIP-10 resolver auth). Dropping it buys 22.1k/name but breaks on-chain node ownership —
   not viable while ENS compatibility is a goal. A "registry-lite" mode without node lookups
   could exist as a separate deployment, not a flag.
3. **`_account` slot** already packs balance + primary + reserve opt-in; the only way to remove
   it is dropping `MAX_IDS` accounting (a griefing guard) — not viable.
4. **`_resolverOf`**: lazy-default write applied — fresh mints no longer pay 22.1k; custom
   resolvers still cost one SSTORE when set. Reclaims only reset a non-default pointer.
5. **Transfer**: tried packing `isPrimary` into the Token slot. Saves ~2.0k/transfer but costs
   ~5.3k on `clearPrimary` (cold write to the old token) → net-negative for "clear primary then
   sell"; reverted.
6. **Views**: ~3k each is one cold SLOAD + ABI dispatch. `_phaseOf` is shared by
   `phase`/`available`; `ownerOfId`/`recordExists` share `_ownerOfLive`. Nothing material left.
7. **Stake helper**: `deposit` is dominated by Lido's `submit` (~90k external); the module's own
   logic adds ~1–3k plus the share accounting. `payRenewal`/`claim` are ~70k, dominated by Lido
   share transfers. Nothing to golf in the core for this.

## 4. Applied in this pass

- **Lazy default resolver**: fresh mints skip the `_resolverOf` SSTORE; `_resolve` falls back to
  `defaultResolver` when stored is `0` (raw `resolver(uint256)` still returns `0`).
  `test_register` 240,191 → 218,066 (**−22,125**).
- **Commitment digest reuse**: internal `_commitmentOf` avoids re-normalizing the already-normalized
  id in `_consumeCommitment` (−132 gas per registration).
- Resolver batch routing cache; L2 `_idsByNode` write skip; renew ownership-first (outsider
  renewals skip the `stakeVault` SLOAD).

## 5. Invariants this analysis relies on

- No add-on is called on a fresh mint (stake claim lives inside `prev_ != 0`).
- `stakeVault`, `_resolverOf` lazy-default and `_idsByNode` fresh-only are the only
  configuration-dependent storage writes in the mint path.
- `forge test --gas-report` aggregate medians are **not** a regression signal; use a scoped
  test or a controlled A/B as documented.
