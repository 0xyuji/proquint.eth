# Proquint Name System — Review

**Scope:** `README.md`, the complete `src/` tree, and the Foundry tests.
**Status:** living document. Fixed items are collapsed into §7; open items and current-pass findings
are §5.

**Design constraint:** hard, immutable core — one deployment. `Proquint is Registry, Registrar,
ERC721` over a shared `Config`: no upgradeability, no module wiring, no cross-contract calls.
`defaultResolver` and `TokenURI` stay replaceable by the shared owner; the registrar business
logic is baked in, so there is no `setRegistrar` to attack.

This is a design/security review, not an audit or a proof of security.

> **Later architecture note:** the core has since moved to bytes4-only storage and the stake layer
> became an external sidecar. References below to `_idsByNode`, `ownerOfNode` on the core,
> `setResolverForNode`, or `Config.stakeVault` describe the reviewed snapshot, not current code.
> Current design: `specs/design.md`, `specs/core-boundary.md`, `specs/stake.md`.

---

## 1. Current model

### ID space
- A `bytes4` ID is two `bytes2` halves, normalized smaller-half-first. Canonical count is
  `C(65536,2) + 65536 = 2,147,516,416` (the `+65536` term is the `p1 == p2` twins, which carry the
  5x price multiplier).
- `NULL_ID` (`0x00000000`) is an unowned tombstone (`owner == 0`, max expiry, not in supply); it
  keeps `bytes4(0)` safe as the "no primary" sentinel.
- `CONTROL_ID` (`0xffffffff`) is a reserved tombstone (`owner == 0`, max expiry, not in supply).
- Admin authority is the shared ERC-173 contract owner (`owner()`), deliberately outside the
  ERC-721 token namespace, so no token path special-cases it.
- Both tombstones are installed structurally in the constructor. The registration gate rejects
  any max-expiry record (an unowned tombstone can never pass the availability test), so a tombstone
  can never be registered; availability comparisons are done in `uint256`.

### States and phases
Two ownership states and four time phases. Phases derive from the record's `expiry`:

```
PRIMARY  _primary[owner] == ID
RESERVE  owner != 0 && primary[owner] != ID

ACTIVE   now < expiry
GRACE    expiry <= now < expiry + 300d          owner may renew; resolves
PREMIUM  expiry + 300d <= now < expiry + 365d   anyone may re-register, decaying surcharge
FREE     after 365d                             plain registration
```

`expiry(bytes4)` returns `0` in FREE (available), and the raw deadline otherwise. Registration is
gated on `expiry == 0`; a `register*` call reclaims a FREE record so the slot reads as `0` after
the fact.

### Economics
- Commit-reveal with a non-refundable 1 szabo commit fee; 25s–25min reveal window; `noBatching`
  tstore guard on commit/register only.
- Exponential rent: `priceWei = (2^years - 1) * 365 szabo` (1 szabo/day base, 0.000365 ETH/yr),
  5x for twins; `MAX_YEARS = 12`. Renewals are marginal — `(2^total - 2^floored) * P` — with the
  cap checked on raw remaining seconds, matching `newExpiry <= now + MAX_YEARS * period`.
- Premium surcharge decays `65 ETH -> 0` over the 65d window; the full payment accrues to the
  Registrar (`withdraw()`), no split.
- A movement charges a **receiver-side** time fee off `expiry`: flat 7 days below 12 reserved IDs,
  then 1 day per ID capped at 255 days (`< GRACE`, so grace always remains). See §2.
- Anyone may renew (ownership unchanged); it is a gift/keep-alive operation.

---

## 2. Expiry / grace / reserve model  [DONE]

The old design ran **two independent deadlines and two independent decay rules**, and the reserve
lifecycle was a second copy of the name lifecycle. It has been replaced by the single-deadline,
receiver-side-fee model described at the end of this section. The old mechanism table and critique
are kept below for context.

### Mechanisms today
| # | Mechanism | Value | Purpose |
| --- | --- | --- | --- |
| 1 | name `expiry` | absolute | registration end |
| 2 | `GRACE_PERIOD` | 300d after expiry | owner renewal window |
| 3 | `PREMIUM_PERIOD` | 65d after grace | priced public re-registration |
| 4 | `reserveExpiry` | `now + 42d..7d` (by count) | reserve claim deadline |
| 5 | `TRANSFER_PENALTY` | 7d | movement cost |
| 6 | `ANYONE_PERIOD` | 7d after reserve expiry | cleanup delay |
| 7 | `MAX_RESERVE_COUNT` | 45 | pending cap |

### What is wrong with the combination
- **Two clocks that can cross.** `reserveExpiry` is independent of `expiry`, so a reserve window
  can outlive the name (`reserveExpiry > expiry`) or the name can expire while the reserve is
  still live. This is the source of the "expired reserve" state and of edge cases in transfer,
  claim, and cleanup.
- **Two decay rules.** A fixed 7d penalty and a count-based reserve window decay. They encode
  different intuitions and are hard to reason about together.
- **Reserve is a second lifecycle.** Name expiry goes grace -> premium -> free; reserve expiry
  goes clean -> burn. Grace does not apply to reserves, so the same record can be in a name phase
  and a reserve phase that disagree.
- **Count-based decay is the wrong signal.** Reserve duration depends on how many other reserves
  the account holds, not on the name's remaining value. Filling the reserve is exactly the griefing
  vector (spam 12–45 IDs to lock an account), and decay makes legitimate late deliveries worse.

### Implemented model — reserve = "owned, not primary"; movement pays a time fee

**Reframe.** The transfer charge is not a penalty, it is **rent paid in time**: a movement consumes
seconds of the name's `expiry`. The reserve is not a second lifecycle; it is simply the set of an
address's owned IDs that are not its primary. This removes the entire separate reserve clock.

**Definitions.**
- `RESERVE` = `owner != 0 && _primary[owner] != id`. No `reserveExpiry` field.
- `count(addr)` = number of reserve IDs owned by `addr`.
- *Movement* = transfer, `moveToReserve`, or primary swap.

**Fee function.** Seconds subtracted from `expiry`, computed on the **receiver** side only — the
sender already paid when they registered or received the ID:

```text
fee(count) = count < 12 ? 7 days : min(count, 255) days
```

| Constant | Value | Meaning |
| --- | --- | --- |
| `FEE_FREE_COUNT` | 12 | below this, the flat default applies |
| `DEFAULT_TRANSFER_FEE` | 7 days | flat fee for a receiver with `< 12` IDs |
| `MAX_IDS` | 255 | per-address cap; fee saturates at 255 days |
| `GRACE` | 300 days | fee cap is `< GRACE`, so a transfer can never consume more than grace |

`count` is the receiver's **balance after** the transfer (so the 255th ID pays 255 days). There is
no separate reserve counter: primary and reserve are the same ERC-721 balance, and the fee keys off
that balance.

**Why receiver-only.** The sender paid at registration or when they received the ID; charging them
again double-counts. The receiver's balance is the congestion signal that matters. The `255 < 300`
relation is what makes the worst case safe: even if the fee consumes all remaining life, at least 45
days of grace always remain, so the name is recoverable.

**Rules.**

| # | Rule | Effect |
| --- | --- | --- |
| R1 | One stored deadline: `expiry`. | ACTIVE/GRACE/PREMIUM/FREE derive from it; there is no reserve clock. |
| R2 | A transfer charges `fee(count)` seconds off `expiry`. | Replaces `TRANSFER_PENALTY`; the charge is rent, not a penalty. |
| R3 | `expiry` may land in the past. | The name then derives GRACE -> PREMIUM -> FREE, exactly like a normal expiry. |
| R4 | `setPrimary(ID)` points the owner at a token; `clearPrimary()` releases it. | Primary is a transfer lock, not a balance category. |
| R5 | `rejectReserve` burns a non-primary token; no refund; active or fully-free only. | The receiver paid nothing; the giver's fee is not refunded (it was a gift). |
| R6 | `balanceOf(to) + 1 <= MAX_IDS` on transfer/registration. | Bounds per-address holdings; the fee saturates below it. |
| R7 | `_idsByNode` is deterministic and never deleted. | Reads validate against `_ownerOf`/`_expiryOf`, so a stale mapping is inert. |
| R8 | A mint to a non-self `to` — `registerReserve` **or** `registerPremium` — requires `_acceptsReserves[to]`. | Closes the free unsolicited-mint vector that could fill a balance to the cap, and (premium) stops a payer claiming a name/reverse record on another address's behalf. |
| R9 | `cleanReserve(id)` burns any fully-free reserve, permissionless. | Makes the cap self-healing: lapsed junk can be cleared without the holder acting. |

**State transitions.**

```
NONE       --register--------> PRIMARY             (mint + setPrimary)
NONE       --registerReserve-> OWNED               (mint, no primary; needs consent if not self)
PRIMARY    --registerPremium-> OWNED + PRIMARY(to) (premium window; needs consent if to != self)
PRIMARY    --clearPrimary----> OWNED               (no fee)
OWNED      --setPrimary------> PRIMARY             (no fee)
OWNED      --transfer--------> OWNED(recipient)    (fee; approval cleared)
PRIMARY    --transfer--------> REVERT PrimaryLocked
OWNED      --rejectReserve---> NONE                (burn; active or FREE only — not grace/premium)
OWNED      --cleanReserve----> NONE                (permissionless burn; fully FREE only)
any        --time-----------> GRACE -> PREMIUM -> FREE
```

**Invariants.**
1. `_primary[owner] == tokenId` iff that token is the owner's primary.
2. A primary token cannot be transferred (`PrimaryLocked`).
3. `sum(balanceOf) == totalSupply` (admin is not a token).
4. A transfer fee is in `[7 days, 255 days]`; `expiry` never increases.
5. Stale `_idsByNode` never resolves a cleared record.

**Full lifecycle trace.**

```text
1. commit(hash)        Registrar records commitments[hash] = now; 1 szabo non-refundable.
2. register(input)     inline gate + reclaim + mint on shared state:
                         -> if a lapsed record exists, clear it in place; write expiry =
                            now + yrs*365d, owner, _idsByNode; _primary[msg.sender] = tokenId.
   registerReserve     same inline gate + mint to `to`, no primary set.
   registerPremium     premium-window reclaim, mint to `to` and set `to`'s primary.
                       Both take a non-self `to` only with that address's opt-in.
3. transfer A -> B     ERC721.transferFrom (all checks inline, shared state, no hooks):
                         require _primary[A] != tokenId (PrimaryLocked);
                         require token exists; require record active;
                         count = balanceOf(B) + 1 (balanceOf(B) for self-transfers);
                         require count <= 255;
                         expiry -= fee(count)                     // past => grace
                       then moves the token; approval cleared.
4. setPrimary(B)       require ownerOf(tokenId) == B and active; _primary[B] = tokenId; no fee.
5. rejectReserve(B)    burn a non-primary token; no refund. Only while the name is active or
                       fully FREE — a grace/premium burn would let the owner skip the premium
                       window and re-register at base price.
6. time                expiry < now -> GRACE (300d) -> PREMIUM (65d) -> FREE (`expiry` reads 0).
```

**Worked edge case.** A name with `1 day` left is transferred to `B` who already holds `254` IDs.
`count = 255`, `fee = 255 days`, `expiry = now + 1d - 255d = now - 254d`. The name is in grace,
whose end is `expiry + 300d = now + 46d`. `B` can renew during grace (which revives `expiry`) and
then `setPrimary`, or `rejectReserve` to burn it once the name is fully FREE. It is never locked
or lost.

**Why this is simpler.**
- One deadline and one lifecycle: grace/premium are shared, and there is no reserve state machine.
- Primary and reserve are the same balance; the only extra state is the primary pointer.
- Deleted `reserveExpiry`, `_computeReserveExpiry`, `ANYONE_PERIOD`, the refund
  rates, the count-based decay table, `reserveCount`, `moveToReserve`, and `claimReserve`.
  (`cleanReserve` survives, re-scoped: the permissionless burn of a *fully-free* reserve — R9.)
- The charge is one pure function of one number.

---

## 3. Separation of concerns  [DONE]

The old `Reserve721` base has been removed, the token layer no longer depends on Solady, and the
ERC-721 implementation has been merged into `Registry` — the registry IS the token contract.
`Proquint` is the only concrete contract and the deploy/test entry point.

| Layer | Owns |
| --- | --- |
| `Config` (abstract) | shared core: all constants, errors, events, state mappings, owner admin |
| `ERC721` (abstract, `is Config`) | transfer surface: `transferFrom`/`safeTransferFrom` with expiry fee + primary lock, approvals, ERC-721 reads |
| `Registry` (abstract, `is Config`) | name domain: primary pointer, resolver pointers, namehash views, `setDefaultResolver` |
| `Registrar` (abstract, `is Config`) | business end: commit-reveal, exponential pricing, premium/renew, burns, `withdraw` — registration kernels are internals on shared state |
| `Proquint` (concrete, `is Registry, Registrar, ERC721`) | the only deployment: `name`/`symbol`/`tokenURI`, `tokenURIGenerator`, constructor wiring |
| `Resolver` | all extra metadata records (`node → key → bytes`) |

How the old crossovers were resolved:

1. **Config is the shared core**: all constants/errors/events/state mappings live there, plus the
   shared owner (`owner()`/`onlyOwner`/`transferOwnership`). Every component (`ERC721`,
   `Registry`, `Registrar`) inherits `Config`, so no value is ever read twice or from two places,
   and there are no external calls between components.
2. **Phase policy** lives in `Registrar` — the business end — while the checks are inline on the
   same shared state: `ERC721.transferFrom` rejects expired tokens and primary-locked names;
   each `register*` path inlines the availability gate (a single `now >= expiry + PREMIUM_END` —
   fresh/burned slots read `0`, tombstones read `max`; a lapsed record is cleared in place).
3. **Reserve deadlines** are gone — there is no reserve clock to enforce.
4. **No write-primitive ceremony** — each `register*` clears a lapsed record in place and writes
   `expiry`/`owner`/`_resolverOf`/`_idsByNode`/`_primary` directly (one write per slot, no
   burn/mint round-trip); `rejectReserve` burns inline. There are no `_mint`/`_burn`/`_register`
   helpers.
5. **Duplicated fee/accounting** is now one inline block: `ERC721.transferFrom` computes the fee
   from the receiver's resulting balance (`balanceOf(to) + 1`; `balanceOf(to)` for self-transfers)
   and subtracts it from `expiry`. There are no transfer hooks.
6. **Duplicate views** share `_idsByNode` and `_ownerOf`.
7. **No privileged surface** — the registrar is merged, so the registration logic is inlined in
   the business paths themselves. There is no `onlyRegistrar`, `setRegistrar`, or `setRegistry`.

There is no `reserveCount` and no reserve counter: primary and reserve are the same ERC-721
balance, and the only extra state is the `_primary` pointer.

---

## 4. Bridge — one-way L1 → L2

Standalone `BridgeManager` on L1, pluggable `IBridgeAdapter` transports, and an `L2Bridge` +
`L2Registry` mirror on L2. **One-way only (L1 → L2); there is no return path by design.** L1
ownership is authoritative and the L2 entry is a resolution mirror. Full send/handle contract:
`src/bridge/README.md`. Tests: `test/Bridge.t.sol` (18).

---

## 5. Open items before freeze

1. **Invariant/state-machine fuzzing** over the transition matrix, with timestamps placed exactly on
   every boundary (`expiry`, `expiry + grace`, `expiry + grace + premium`). Partial: pricing and the
   `phase`/`owner`/`available` cross-check are fuzzed; the full transition matrix is not.
2. **Boundary tests** — transfer at exactly the fee boundary; premium at both edges; renewal at the
   last grace second; transfer fee landing exactly in grace.
3. **Delegation wire format** — single delegation forwards ENSIP-10 getter calldata; batch delegation
   sends the custom `resolve("", abi.encode(node, keys))`. Delegate behavior is now tested
   (`test_delegate_notServedAfterTransfer`, malformed-batch and stale-delegate cases); what is still
   missing is a delegate that implements **both** wire formats, since a delegate must serve both the
   single (`fallback`/`resolve`) and batch (`readBatch`) paths.
4. **Payout policy** — who receives revenue, delayed vs immediate, and the best-effort behavior when
   a recipient rejects ETH (events for both).

Resolved since the previous pass (now in §7): malformed compressed reads (§7 `_getLocal` guard),
phase/quote views (`phase(bytes4)`/`available(bytes4)`), commitment domain separation
(`makeCommitment` binds `address(this)` + `block.chainid`), the unsolicited-mint surface (opt-in
consent on **both** mint-to-others paths + permissionless `cleanReserve`), and the overloaded
lookups (`ownerOfId`/`ownerOfNode`, `resolverOfId`/`resolverOfNode`, `setResolverForId`/`setResolverForNode`).

### 5.1 Findings from the current pass

- **Unsolicited-mint griefing (security).** `registerReserve(input, to)` minted a reserve to any
  address for free, so an attacker could fill a victim's `MAX_IDS` balance (cap 255, up from the old
  inbox cap 45) and block their registrations and incoming transfers; the old permissionless
  `cleanInbox` was gone, and a lapsed reserve still counted toward `_balanceOf`, so the block did not
  expire. The sharper sibling is `registerPremium(input, to)`: it took the same un-consented `to` and
  additionally wrote `to`'s primary, so a payer could claim a name *and* a reverse record on a
  stranger's address for the base price plus a near-zero end-of-window premium (~0.0004 ETH).
  **Resolved** — (a) **both** mint-to-others paths now require the recipient's opt-in
  (`setAcceptsReserves`, default off, `UnsolicitedReserve`), closing the free push and the primary
  seizure; (b) a permissionless `cleanReserve(id)` burns any fully-free reserve (past `PREMIUM_END`,
  already re-registrable) to release the holder's slot, making the cap self-healing. Unsolicited
  ERC-721 transfers remain (standard) but cost the sender the token. Tested in
  `test_registerReserve_revert_unsolicited`, `test_registerReserve_toSelf_noConsent`,
  `test_registerPremium_revert_unsolicited`, `test_setAcceptsReserves_toggles`, and the
  `test_cleanReserve*` suite.
- **`registerPremium` leaves a commented-out state write** (`src/Registrar.sol:200`,
  `//_idsByNode[LibProquint.namehash4(ID)] = tokenId;`). Not a bug — `_idsByNode` is deterministic
  (`node = namehash4(ID)`) and was written by the original `register`/`registerReserve`, so the
  premium path is redundant.
  **Resolved** — the dead line was replaced with a comment explaining why the write is omitted.
- **Dapp ABI state-mutability drift** (`dapp/src/libs/abi/ERC721ABI.ts:206`): `makeCommitment` was
  declared `pure` in `REGISTRAR_ABI` while the contract is `view` (it reads `block.chainid` and
  `address(this)`). Selector and read behavior are unaffected.
  **Resolved** — the client ABI now declares `view`.
- **`rejectReserve` is unreachable for a fully-free owned name in the dapp**
  (`dapp/src/components/profile/ReserveActionsSection.tsx`). The section is rendered only when the
  name is active (`ProfileName.tsx:171`), and it classifies using the *effective* `expiry(bytes4)`,
  which is `0` once the name is fully free. The contract allows `rejectReserve` on a fully-free owned
  token (`exp > now || now >= exp + PREMIUM_END`), but the UI shows neither the action nor a way to
  reach it. Classify from the raw `expiry(uint256)` / `ownerOf` and widen the render condition if
  burn-in-free is meant to be user-reachable.
  **Open** — documented as a UI limitation in `tasks.md` P3; the in-section guard now mirrors the
  effective-expiry reality (`rejectable = expiry > now`).
- **Renewal value during late grace** (`src/Registrar.sol:230`): `newExpiry = exp + yrs * period` is
  anchored to the old (already-past) `expiry`, so renewing near the end of grace buys a full year at
  the marginal price but yields only the remaining grace-to-anniversary time. This matches ENS
  semantics.
  **Resolved** — documented in `specs/registrar.md` ("Renewal is anchored to `expiry`, not `now`")
  and asserted in `test_renew_atGraceBoundary_renewStillWorks` (forward coverage `= year − GRACE`).

---

## 6. Naming convention

- `id` = raw user input (pre-normalization).
- `ID` = normalized canonical value. Once normalized, use `ID` for the rest of the function.

Applied across `Registry`/`Registrar`: external `bytes4` parameters are `id`; the normalized local
is `ID`. Views that only forward the normalized value to a helper (`resolver`/`owner`) skip it.

---

## 7. Fixed (changelog)

Collapsed from the earlier long-form review. All items below are implemented and tested.

- Admin is the shared ERC-173 contract owner (`owner()`), outside the ERC-721 token namespace.
  Removed the `CONTROL_ID` admin NFT and every per-tx `if (id == CONTROL_ID)` /
  `require(id != CONTROL_ID)` branch; both endpoints are now unowned max-expiry tombstones.
  `sum(balanceOf) == totalSupply` holds with `totalSupply` starting at 0.
- `renew` rejects reserved max-expiry IDs with `NotMinted` — tombstones have no owner, so the
  minted gate fires before pricing. The grace comparison is `uint256`, so there is no `uint64` panic.
- Decoder validates every position against its role mask: invalid/non-ASCII/uppercase/digit input
  and a vowel or `-` at a consonant position all revert `InvalidCharacter` (no silent aliasing to
  consonant index 0). The `CONSONANT_MASK`/`VOWEL_MASK` constants have the shape Solady's
  `LibString.is7BitASCII(s, allowed)` consumes, are generated by `to7BitASCIIAllowedLookup`, and
  are asserted in tests — no separate alphabet pass is needed since the role masks alone pin
  every byte.
- No premium split — the full premium accrues to the Registrar; burns have no refund.
- Renewal accepts `MAX_YEARS` (12), consistent with `register`.
- Resolver `supportsInterface` (ERC-165, ENSIP-10); dead `_delegateMulticall` removed; malformed
  delegate return guarded.
- `resolverOfId` returns `0` for unminted IDs, matching `resolverOfNode`.
- Non-refundable 1 szabo commit fee.
- Reserve model unified with the name lifecycle: removed `reserveExpiry`, `_computeReserveExpiry`,
  `ANYONE_PERIOD`, and the reserve refund rates. A transfer charges a receiver-side
  time fee off `expiry` (flat 7d below 12 IDs, then 1 day per ID capped at 255d). `rejectReserve`
  burns with no refund, but only while the name is active or fully free — burns are blocked during
  grace/premium so the premium window can't be skipped. `MAX_IDS = 255`.
- **Unsolicited-mint griefing closed on both mint paths.** `registerReserve(input, to)` **and**
  `registerPremium(input, to)` with `to != msg.sender` now require `_acceptsReserves[to]`
  (`setAcceptsReserves`, default off, `UnsolicitedReserve`), so a balance cannot be filled with free
  junk mints to exhaust `MAX_IDS` — and, on the premium path (which also writes `to`'s primary), a
  payer cannot claim a name *and* a reverse record on another address's behalf. Minting to yourself
  needs no consent. A permissionless `cleanReserve(id)` burns any fully-free reserve (past
  `PREMIUM_END`, already re-registrable) to release the holder's slot, making the cap self-healing
  against lapsed junk pushed by transfers. Unsolicited ERC-721 transfers remain (standard) but cost
  the sender the token, which the holder can burn.
- **Overload-free lookups.** `ownerOfId`/`ownerOfNode`, `resolverOfId`/`resolverOfNode`,
  `setResolverForId`/`setResolverForNode` replace the `bytes4`/`bytes32` overloads, so no client has
  to depend on ABI declaration order (viem's `getAbiItem` keeps the *last* arg-compatible overload,
  which made `owner`/`resolver` calls order-sensitive). `expiry` stays overloaded — `bytes4` is the
  effective deadline, `uint256` the raw one — and is unambiguous. The client-mirrored constants
  (`MAX_IDS`, `FEE_FREE_COUNT`, `DEFAULT_TRANSFER_FEE`, pricing/commit) are `public` on-chain and in
  `PROQUINT_ABI`, so the dapp's mirror can be verified.
- **One deployment, composed of abstract components** — `Proquint is Registry, Registrar, ERC721`,
  all on a shared `Config` (constants/errors/events/state/owner). `Inbox721`,
  `Reserve721`, and the standalone `Registrar` contract are deleted; there is no `setRegistrar`,
  `onlyRegistrar`, or cross-contract call anywhere. The token layer is two solo mappings
  (`_expiryOf`, `_resolverOf`), the primary pointer, and an `ERC721.transferFrom` that carries the
  primary lock, token checks, and fee in one place. There are no virtuals/overrides anywhere —
  no function is defined in two bases. `Registrar` is the business end: commit-reveal, pricing,
  payment — its registration paths write the shared state directly (no shared kernel).
- `_idsByNode` is deterministic and no longer deleted on burn/clear; reads validate against
  `_ownerOf`/`_expiryOf`.
- Renamed `Inbox721` -> `Reserve721` -> folded into `Registry`.
- Bridge subsystem added (one-way L1 -> L2); the generic entry point binds `l1ChainId` as well as
  `l1Sender`, so a shared multi-source messenger cannot replay another chain's message.
- Registration/renewal paths take `(bytes4 ID, ..., uint8 yrs)` and compute expiry as
  `now + yrs * 365d` in `Registrar`. `transferFrom` raises `NonexistentToken` for unknown tokens;
  the fee subtraction is plain checked math — `expiry` is a live timestamp (`> now`) and the
  fee is bounded at 255 days, so it cannot underflow on any real chain.
- **One lifecycle gate, `expiry == 0` means available.** `GRACE_PERIOD`/`PREMIUM_PERIOD` moved into
  `Config` (public constants, with `PREMIUM_END` = grace + premium) and `_clearIfExpired` was
  removed. `expiry(bytes4)` now returns the effective deadline: `0` once `now >= expiry +
  PREMIUM_END` (never registered, burned, or fully expired), and the raw deadline while
  active/grace/premium. Each `register*` inlines the gate — a single `now >= expiry + PREMIUM_END`
  require covers fresh/burned slots (`0` passes on any real chain) and max-expiry tombstones —
  then the lapsed record is cleared in place and `expiry`/`owner`/`_resolverOf`/`_idsByNode` are
  each written once — reverting `NameNotAvailable` for live names and tombstones alike.
- **Flattened architecture.** `Proquint is Registry, Registrar, ERC721` — abstract components on
  the shared `Config` core. All constants, errors, events, and state mappings live on `Config`, so
  tests use `Config.<Error>` and no component redeclares them.
- **Audit fixes (P0).** `UniversalResolver` scopes a delegate to its setter (`delegateSetBy[node]`,
  served only while the setter is the current owner); `OPStackAdapter`/`GenericMessengerAdapter`
  gate `send` on an immutable `manager`; `OPStackAdapter` frames the payload in
  `onL1Message(bytes)`'s selector. `readBatch` decodes a delegate's `bytes[]` via an external
  self-call and checks the length. See `x-ray/pashov-ai-audit-report-20260917-003320.md`.
- **Follow-up hardening.** Half-open premium window `(expiry+GRACE, expiry+GRACE+PREMIUM)` (no 1s
  grace/premium overlap); `makeCommitment` binds `address(this)` + `block.chainid`;
  `UniversalResolver._getLocal` falls back to raw bytes on a malformed compressed payload;
  `L2Registry.setOwner` rejects `id == 0` and `0xffffffff`; new `phase(bytes4)`/`available(bytes4)`
  quote views. Renewal pricing keeps its floor as a deliberate yearly-renewal activity discount.
- **Edge-case review follow-ups.** `UniversalResolver.setDelegate` rejects `address(this)`
  (no self-delegation recursion); `BridgeManager.quoteBridge(id, chainId, to)` passes `to` through;
  dapp availability distinguishes in-flight (`loading`) from FREE (`0n`) and gates `rejectReserve`
  to active/free names.
- Test count: 229.

---

## 8. Future extensions (brief)

- **Stealth delivery.** Use ERC-5564 for one-time destinations and ERC-4337 for sponsored first
  claim; the resolver can expose a public meta-address. This gives recipient unlinkability, not a
  shielded transfer — `Transfer` still exposes the token ID.
- **Proquint addresses.** A 20-byte address renders as ten quints; use an explicit `pa:`/`pq:`
  prefix and a checksum so it cannot be confused with a claimed 4-byte name.
- **ENSv2 lessons.** Keep ownership/resolver/phase explicit; do not overbuild hierarchy for a flat
  32-bit namespace.

Reference: ERC-5564, ERC-6538, ERC-1271, ERC-6492, ERC-4337, ERC-4494, ERC-721, ENSv2.
