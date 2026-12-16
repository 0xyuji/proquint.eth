# Invariant Map

> **Archived snapshot:** consent and refund claims here may not describe current code.
> See `specs/core/edges.md` and `specs/economics/reserve-refund-decision.md`.

> Proquint Name System | 24 guards | 15 inferred | 3 not enforced on-chain

---

## 1. Enforced Guards (Reference)

Per-call preconditions. Heading IDs below (`G-N`) are anchor targets from x-ray.md attack surfaces.

#### G-1
`require(uint256(keccak256(abi.encodePacked(commitment, msg.sender))) >> (256 - minCommitmentBits) == 0, InsufficientWork())` · `Registrar.commit` · Configurable computational friction; zero difficulty disables it and PoW cannot prevent storage spam

#### G-2
`require(block.timestamp > commitments[commitment] + MAX_COMMITMENT_AGE, CommitmentExists())` · `Registrar.commit` · Prevents overwriting a live commitment — must wait until expiry before re-committing same hash

#### G-3
`require(msg.value >= price, InsufficientPayment())` · `Registrar.register` · Enforces correct ETH payment for registration — underpayment reverts

#### G-4
`require(_primary[msg.sender] == 0, HasPrimary())` · `Registrar.register` · One primary per address — prevents caller from registering a new primary while already holding one

#### G-5
`require(block.timestamp >= uint256(_expiryOf[tokenId]) + PREMIUM_END, NameNotAvailable())` · `Registrar.register` / `registerReserve` · Name availability gate — slot must be fully free (past premium end) to register

#### G-6
`require(_balanceOf[...] < MAX_IDS, TooManyIds())` · `Registrar.register` / `registerReserve` / `registerPremium` · Balance cap: max 255 names per address

#### G-7
`require(block.timestamp >= committedAt + MIN_COMMITMENT_AGE, CommitmentTooNew())` · `Registrar._consumeCommitment` · Commit-reveal delay minimum (25s) — prevents same-block front-running

#### G-8
`require(block.timestamp <= committedAt + MAX_COMMITMENT_AGE, CommitmentTooOld())` · `Registrar._consumeCommitment` · Commitment expiry (25 min) — forces timely reveal

#### G-9
`require(yrs > 0 && yrs <= MAX_YEARS, InvalidYears())` · `Registrar.priceWei` · Registration duration bounded [1, 12] years

#### G-10
`require(_primary[from] != tokenId, PrimaryLocked())` · `ERC721.transferFrom` · Primary transfer lock — a name set as primary cannot be transferred until cleared

#### G-11
`require(_expiryOf[tokenId] > block.timestamp, Expired())` · `ERC721.transferFrom` · Only live (non-expired) names can be transferred

#### G-12
`require(count <= MAX_IDS, TooManyIds())` · `ERC721.transferFrom` · Receiver balance cap (255) enforced on transfer

#### G-13
`require(_ownerOf[tokenId] == msg.sender, NotOwner())` · `Registry.setPrimary` · Only token owner can set primary

#### G-14
`require(_expiryOf[tokenId] > block.timestamp, Expired())` · `Registry.setPrimary` · Only live names can become primary

#### G-15
`require(_ownerOf[tokenId] == msg.sender, Unauthorized())` · `Registry._setResolver` · Only name owner can change resolver

#### G-16
`require(_expiryOf[tokenId] > block.timestamp, Expired())` · `Registry._setResolver` · Resolver changes blocked for expired names

#### G-17
`require(msg.sender == l2Messenger, Unauthorized())` · `L2Bridge.onL1Message` · L2 message authentication — only canonical messenger accepted

#### G-18
`require(IL2CrossDomainMessenger(l2Messenger).xDomainMessageSender() == l1Sender, Unauthorized())` · `L2Bridge.onL1Message` · L1 sender verification on OP Stack path

#### G-19
`require(msg.sender == owner || msg.sender == IProquintOwner(registry).ownerOfId(id), Unauthorized())` · `BridgeManager.bridge` · Bridge authorization — only L1 name owner or manager owner

#### G-20
`require(to != address(0), ZeroAddress())` · `L2Registry.setOwner` · L2 mirror owner cannot be set to zero

#### G-21
`require(op == BridgeMessage.OP_SET_OWNER, BadOp())` · `L2Bridge._apply` · Only OP_SET_OWNER opcode accepted — rejects unknown future opcodes

#### G-22
`require(extra <= type(uint32).max, GasLimitOverflow())` · `OPStackAdapter.send` · Gas limit overflow check before uint32 cast

#### G-23
`require(to == msg.sender || _acceptsReserves[to], UnsolicitedReserve())` · `Registrar.registerReserve` **and** `Registrar.registerPremium` · Unsolicited mints need the recipient's opt-in — prevents filling a balance to the `MAX_IDS` cap, and (on the premium path, which also writes `to`'s primary) prevents claiming a name/reverse record on someone else's behalf

#### G-24
`require(block.timestamp >= uint256(_expiryOf[tokenId]) + PREMIUM_END, Expired())` · `Registrar.cleanReserve` · Permissionless cleanup is restricted to fully-free reserves

---

## 2. Inferred Invariants (Single-Contract)

---

#### I-1

`Conservation` · On-chain: **Yes**

> `_totalSupply == Σ {1 for each tokenId where _ownerOf[tokenId] != address(0)}`

**Derivation** — Δ-pair: `Registrar.register` (`++_totalSupply` paired with `_ownerOf[tokenId] = msg.sender` — only when `prev_ == address(0)`), `Registrar.registerReserve` (same pattern), `Registrar.rejectReserve` / `Registrar.cleanReserve` (`--_totalSupply` paired with `delete _ownerOf[tokenId]`). When reclaiming a lapsed record (prev_ != 0), `_totalSupply` is not decremented since the slot was never vacated — conservation holds.

**If violated** — `totalSupply()` lies; downstream integrations tracking NFT count break.

---

#### I-2

`Conservation` · On-chain: **Yes**

> `_balanceOf[addr] == |{tokenId : _ownerOf[tokenId] == addr}|` for every address

**Derivation** — Δ-pair: Every path that writes `_ownerOf[tokenId] = addr` also does `++_balanceOf[addr]`, and every path that removes ownership (`delete _ownerOf[tokenId]` or `_ownerOf[tokenId] = other`) also does `--_balanceOf[addr]`. Traced across: `Registrar.register`, `Registrar.registerReserve`, `Registrar.registerPremium`, `Registrar.rejectReserve` / `Registrar.cleanReserve`, and `ERC721.transferFrom`.

**If violated** — `balanceOf()` desyncs from actual ownership; transfer fee calculation (`count = _balanceOf[to] + 1`) miscalculates; MAX_IDS cap bypassed or falsely triggered.

---

#### I-3

`Bound` · On-chain: **Yes**

> `_balanceOf[addr] ∈ [0, 255]` for every address

**Derivation** — Guard-lift: `require(_balanceOf[...] < MAX_IDS, TooManyIds())` in `Registrar.register`, `registerReserve`, `registerPremium`, and `ERC721.transferFrom`. All four write-sites that increment `_balanceOf` have the guard immediately before. Decrement sites (`register`/`registerReserve`/`registerPremium` reclaim, `rejectReserve`, `cleanReserve`, `transferFrom`) cannot underflow in isolation since they only fire when the record's owner is the decremented account.

**If violated** — Balance exceeds 255; transfer fee computation (`count * 1 days`) overflows uint64 expiry arithmetic; gas limits on iteration over a user's names.

---

#### I-4

`Bound` · On-chain: **Yes**

> Registration duration in [1, 12] years (yrs ∈ [1, MAX_YEARS])

**Derivation** — Guard-lift: `require(yrs > 0 && yrs <= MAX_YEARS, InvalidYears())` in `Registrar.priceWei` and `Registrar.renewPriceWei`. Every `_expiryOf` write site calls one of these two pricing functions with `yrs` first. Renewal adds `yrs * REGISTRATION_PERIOD` and the guard checks `remaining + yrs * REGISTRATION_PERIOD <= MAX_YEARS * REGISTRATION_PERIOD`.

**If violated** — Unbounded expiry extension; names could be locked for centuries.

---

#### I-5

`StateMachine` · On-chain: **Yes**

> Tombstone IDs (`NULL_ID = 0`, `CONTROL_ID = 0xffffffff`) have `_expiryOf == type(uint64).max` and are permanently unregisterable.

**Derivation** — Edge: `Config` constructor sets `_expiryOf[NULL_ID] = type(uint64).max`, `_expiryOf[CONTROL_ID] = type(uint64).max` (one-shot). The availability gate `require(block.timestamp >= uint256(_expiryOf[tokenId]) + PREMIUM_END, NameNotAvailable())` in `Registrar.register`/`registerReserve` rejects `type(uint64).max` forever since `uint256(max) + PREMIUM_END > any realistic timestamp`.

**If violated** — Reserved sentinel IDs become registerable; breaks null-pointer assumptions in primary mapping.

---

#### I-6

`Bound` · On-chain: **Yes**

> Commit-reveal timing: `MIN_COMMITMENT_AGE (25s) <= reveal_delay <= MAX_COMMITMENT_AGE (25 min)`

**Derivation** — Guard-lift: `Registrar._consumeCommitment` enforces both bounds on every `register`/`registerReserve`/`registerPremium` path. The `commitments` mapping only has one write site (`Registrar.commit`), and the read + delete in `_consumeCommitment` is the sole consumer.

**If violated** — Commit-reveal front-running protection bypassed (too short) or permanent commitment lockout (too long).

---

#### I-7

`Conservation` · On-chain: **Yes**

> Transfer fee is bounded: `fee ≤ 255 days` (MAX_IDS cap on receiver balance ensures `count ≤ 255`).

**Derivation** — Δ-pair: `ERC721.transferFrom` does `_expiryOf[tokenId] -= count < FEE_FREE_COUNT ? DEFAULT_TRANSFER_FEE : uint64(count * 1 days)`. The `count = _balanceOf[to] + 1` is bounded by `require(count <= MAX_IDS)`. Since `MAX_IDS = 255`, `count * 1 days ≤ 255 days < GRACE_PERIOD (300 days)`.

**If violated** — Transfer could consume entire expiry, making name instantly available and bypassing grace/premium lifecycle.

---

#### I-8

`Temporal` · On-chain: **Yes**

> Name lifecycle: ACTIVE (`expiry > now`) → GRACE (300d) → PREMIUM (65d) → FREE. No function can reverse the state once fully elapsed.

**Derivation** — Temporal: `_expiryOf[tokenId]` is only increased by `Registrar.register`/`registerReserve`/`registerPremium` (which require the slot to be FREE) and `Registrar.renew` (which requires `block.timestamp <= exp + GRACE_PERIOD`). The `transferFrom` fee can only decrease `_expiryOf`. No function sets `_expiryOf` backwards to an active state from a free state without passing the full availability gate.

**If violated** — Expired names could be revived without going through the premium auction mechanism.

---

#### I-9

`StateMachine` · On-chain: **Yes**

> A primary name cannot be transferred: `transferFrom` reverts `PrimaryLocked` if `_primary[from] == tokenId`.

**Derivation** — Edge: `ERC721.transferFrom` does `require(_primary[from] != tokenId, PrimaryLocked())`. The only paths that set `_primary[addr] = tokenId` are `Registrar.register`, `Registrar.registerPremium`, and `Registry.setPrimary`. The only paths that clear it are `Registry.clearPrimary`, `Registry.setPrimary` (overwrite), and the reclaim paths in `register`/`registerPremium` (clearing the previous owner's primary).

**If violated** — Primary names transferable; breaks reverse-registrar semantics; name could resolve to wrong address.

---

#### I-10

`Bound` · On-chain: **Yes**

> `rejectReserve` only burns active or fully-free names: `exp > block.timestamp || block.timestamp >= uint256(exp) + PREMIUM_END`; `cleanReserve` only burns fully-free names: `block.timestamp >= uint256(exp) + PREMIUM_END`

**Derivation** — Guard-lift: `Registrar.rejectReserve` / `Registrar.cleanReserve`. This prevents burning during grace/premium, which would let the owner skip the premium window and re-register at base price.

**If violated** — Premium window bypass; economic invariant of the auction mechanism broken.

---

#### I-11

`Bound` · On-chain: **Yes**

> Premium price decays linearly from 65 ETH to 0 over 65 days: `premium = PREMIUM_START * (premiumStart + PREMIUM_PERIOD - block.timestamp) / PREMIUM_PERIOD`

**Derivation** — Guard-lift: `Registrar.registerPremium` checks `block.timestamp > premiumStart && block.timestamp < premiumStart + PREMIUM_PERIOD` (half-open) and computes the linear decay within that range. No other write site exists for premium pricing.

**If violated** — Premium bypass or overcharge; auction mechanism broken.

---

#### I-12

`Bound` · On-chain: **Yes**

> No mint can write to a non-consenting address, and a balance of lapsed junk can be cleared by anyone.

**Derivation** — Guard-lift: both mint-to-others paths — `Registrar.registerReserve` and `Registrar.registerPremium` — require `to == msg.sender || _acceptsReserves[to]` (`UnsolicitedReserve`), so only a self-mint or an opted-in recipient can be minted to. `Registrar.cleanReserve` burns any fully-free reserve permissionlessly, and `Registrar.rejectReserve` lets the holder burn an active-or-free one, so the balance slot is always recoverable. Unsolicited ERC-721 transfers remain (standard) but cost the sender the token, which the holder can burn.

**If violated** — A balance could be filled to the cap to block registrations and incoming transfers (denial of service).

---

## 3. Inferred Invariants (Cross-Contract)

---

#### X-1

On-chain: **Yes**

> UniversalResolver auth delegates to `registry.ownerOfNode(node)` for write authorization — assumes the registry returns `address(0)` for expired/unowned names.

**Caller side** — `Resolver._nodeOwner(node)` calls `registry.ownerOfNode(node)`.

**Callee side** — `Registry.ownerOfNode(bytes32 node)` calls `_ownerOfLive(_idsByNode[node])` which returns `address(0)` when `_expiryOf[tokenId] <= block.timestamp`.

**If violated** — Expired name's previous owner retains resolver write access.

---

#### X-2

On-chain: **Yes**

> `BridgeManager.bridge()` reads L1 ownership via `IProquintOwner(registry).ownerOfId(id)` to authorize bridge calls. Assumes the registry returns live owner only.

**Caller side** — `BridgeManager.bridge` — `IProquintOwner(registry).ownerOfId(id)`.

**Callee side** — `Registry.ownerOfId(bytes4 id)` returns `_ownerOfLive(...)` which returns `address(0)` for expired names.

**If violated** — Expired name could be bridged to L2, creating a stale L2 mirror.

---

#### X-3

On-chain: **No**

> L2 mirror assumes L1 state is authoritative — `L2Registry.setOwner()` does not verify the name is still active on L1 at relay time.

**Caller side** — `L2Bridge._apply` — `registry.setOwner(id, to)` called after authenticating L1 sender.

**Callee side** — `L2Registry.setOwner` writes `_owners[id] = to` unconditionally (no expiry check, by design since L2 is a mirror).

**If violated** — L2 mirror could show an owner for an L1-expired name. Mitigated by design: L2 is subordinate to L1, and re-bridging corrects stale entries.

---

#### X-4

On-chain: **No**

> Bridge payload carries no nonce or timestamp — `setOwner` is idempotent so replay is harmless for OP_SET_OWNER, but a future stateful opcode without replay protection could be exploited.

**Caller side** — `BridgeManager.bridge` — `BridgeMessage.encodeSetOwner(id, to)` — no nonce field.

**Callee side** — `L2Bridge._apply` decodes and applies with no replay check.

**If violated** — Currently harmless (idempotent). Future opcodes could be replayed.

---

## 4. Economic Invariants

---

#### E-1

On-chain: **Yes**

> Total protocol revenue = Σ registration fees + Σ premium surcharges + Σ renewal fees. Paid registration/renewal paths refund excess; commits are nonpayable. Contract balance can also include unsolicited ETH and is reduced by refunds, rejection payouts, and `withdraw()`.

**Follows from** — `I-1` (conservation of token supply) + `I-4` (bounded duration → bounded price) + `I-11` (premium pricing formula).

**If violated** — Contract balance incorrect; owner `withdraw()` either extracts too much (draining user overpayments that should have been refunded) or too little.

---

#### E-2

On-chain: **Yes**

> The premium window is economically airtight: a name entering grace cannot be burned (`I-10` blocks `rejectReserve` during grace/premium), transferred (ERC721.sol:102 blocks expired transfers), or re-registered at base price (Registrar.sol:73 blocks until `PREMIUM_END`). The only paths are: renew during grace, or pay the premium, or wait until fully free.

**Follows from** — `I-8` (lifecycle state machine) + `I-10` (burn restriction) + `I-9` (primary lock) + `G-5` (availability gate) + `G-11` (transfer expiry check).

**If violated** — Premium window bypassed; expired names reclaimed for free, destroying the auction revenue model.

---

#### E-3

On-chain: **Yes**

> Transfer fee can never make a name instantly available: `fee ≤ 255 days < GRACE_PERIOD (300 days)`, so at least 45 days of grace always remain after worst-case transfer.

**Follows from** — `I-3` (balance bound 255) + `I-7` (fee bounded by balance) + `I-8` (lifecycle with 300-day grace).

**If violated** — A single transfer could expire a name past grace, bypassing the premium window.
