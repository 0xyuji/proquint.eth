# Spec — `Registrar` (`src/Registrar.sol`)

Business component over shared `Config`: commit-reveal, pricing, registration paths, renewal,
burn/refund, and fee withdrawal. Hot paths are inline; `commit` and all `register*` paths use
`noBatching` (one guarded success per tx per deployment); `renew` is permissionless and batchable.

## Commit-reveal & pricing

- `makeCommitment(bytes4 id, bytes27 secret, address recipient)` hashes
  `normalize(id) ‖ secret ‖ recipient ‖ address(this) ‖ block.chainid`.
- `commit(bytes32 commitment)` checks leading-zero bits of
  `keccak256(commitment ‖ msg.sender)` against `commitmentBits()`, requires the slot free/aged
  (`> committedAt + MAX_COMMITMENT_AGE`), stores `block.timestamp`, emits `Committed`.
  Difficulty may be dynamic (base `minCommitmentBits`, ceiling `maxCommitmentBits`): completed
  windows adjust ±1 bit at count thresholds/idle decay, clamped; changes never invalidate
  existing commitments.
- Reveal window: `committedAt + 25s <= now <= committedAt + 25min`; commitment deleted on
  success. Availability/primary gates precede consumption so doomed reveals do not burn it.
- `priceWei(uint8 yrs) = (2^yrs − 1) × PRICE_PER_YEAR`; `renewPriceWei(uint8 yrs, uint256
  remaining)` charges newly crossed year boundaries `(((2^yrs − 1) << floor(remaining/PERIOD))
  × PRICE_PER_YEAR)` and caps raw seconds at `MAX_YEARS`; both `public pure`, `InvalidYears`.
  Pricing is identical for all registerable IDs (no twin multiplier).

## Registration paths

Input: `bytes32 = bytes1(yrs) ‖ bytes4(id) ‖ bytes27(secret)`; `renew` uses `bytes5`.
Each path decodes/normalizes inline, computes price/payment, checks availability/primary gates,
consumes the commitment inline, reclaims or mints, writes one packed `Token` and account, emits
events, optionally records difficulty, then refunds excess ETH.

- `register`: fresh or fully-free non-twin; caller must have no live primary (dead pointer
  self-clears); sets caller primary (`PrimarySet(msg.sender, ID)`).
- `registerTo(bytes32, address to)`: `to != 0`; no primary set; same availability/twin gate.
- `registerPremium`: self-only caller becomes owner+primary; requires record expiry nonzero and
  `now ∈ (expiry + GRACE, expiry + GRACE + PREMIUM)` (half-open); adds decaying surcharge
  `PREMIUM_START × (premiumStart + PREMIUM_PERIOD − now) / PREMIUM_PERIOD`; handles burned
  zero-owner records as fresh supply mints and owned lapsed records as reclaims.
- Twins (`P1 == P2`) are rejected by `register`/`registerTo` and implicitly by premium; `renew`
  never needs a twin recheck. Fresh slots (`expiry == 0`) are available even below
  `PREMIUM_END` on low-timestamp chains.
- Reclaim clears approval, previous owner's primary/balance, and `_resolverOf[ID]`; emits
  `Transfer(prev,0,ID)` then `Transfer(0,new,ID)` (events use `uint256(uint32(ID))` for Transfer).
  Balance cap `MAX_IDS` is checked after reclaim; fresh slots increment `_totalSupply`.

## Renew & burn

- `renew(bytes5 input)` requires minted live raw owner, `now <= expiry + GRACE`, valid marginal
  price; extends from old expiry, emits `Renewed(ID, newExpiry)`, ownership unchanged; anyone pays.
- `burn(bytes4 id)` requires caller owner, not primary, and active or fully free
  (`exp > now || now >= exp + PREMIUM_END`); clears approval/resolver, decrements balance/supply,
  writes zero-owner record with back-dated expiry `burnedAt + BURN_WAIT − GRACE_PERIOD` (modern
  timestamp assumption), emits `Transfer(msg.sender,0,ID)` and `Burned(ID,holder,refund,premiumStart)`.
- Refund quote: `max(30, ceil(max(expiry − now,0)/1 day)) × PRICE_PER_DAY`, paid best-effort
  `min(quote, address(this).balance)`. `refundQuote(bytes4)` returns 0 for unowned records.
- `withdraw()` `onlyOwner`: emits `FeesWithdrawn` then sends whole balance. No escrow; refunds can
  be underfunded after withdrawal. A receiver that cannot accept ETH reverts a nonzero refund.

## Integration

`IProquint` mirrors the ABI; `ReputationStake` calls permissionless `registerTo`/`renew`;
`BridgeManager` reads `ownerOfId`; `Proquint` is the only deployment.
