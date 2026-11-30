# Proquint Name System

Human-readable, pronounceable 4-byte identifiers as ERC-721 NFTs: research into an alternative
Ethereum namespace that can be consumed from L2s through external adapters or mirrors.

**R&D / pre-audit, not ready for deployment.** The core premise is one ID-as-NFT with
**paid renewal as attendance**: anyone may pay the real renewal price; multi-year registration
is exponentially priced. Registry, Registrar and ERC-721 share one immutable core; an external
resolver can change record behavior but cannot patch the core's ownership, pricing or expiry.
Current work is limited to core design, pricing, invariant coverage, and semantics-preserving
optimization. See [`specs/scope.md`](specs/scope.md) for the authoritative scope,
[`specs/economics/attendance.md`](specs/economics/attendance.md) for checked 1-/2-year boundary math, and
[`specs/research/core-footnotes.md`](specs/research/core-footnotes.md) for removed approaches.
The format-only local ERC draft is [`docs/ERC.md`](docs/ERC.md); it follows the **original**
proquint bit order, which currently differs from `LibProquint` (see
[`docs/format-compat.md`](docs/format-compat.md)). Possible external privacy experiments
and limitations are in [`docs/privacy.md`](docs/privacy.md). The identifier draft
specifies neither pricing nor an ENS protocol deployment.

A **proquint** encodes 4 bytes (`bytes4`) into an 11-character label like `babab-dabab` using a consonant-vowel pattern (CVCVC-CVCVC). IDs are **normalized** so the smaller half always comes first — `dabab-babab` and `babab-dabab` resolve to the same token. Two IDs are reserved forever via max-expiry constructor tombstones: `0x00000000` is the unowned null/blank sentinel (never mintable), and `0xffffffff` is reserved (never mintable). Admin authority is the shared ERC-721 contract owner (`owner()`), outside the ERC-721 token namespace.

## Architecture

```
src/Proquint.sol           — the deployment: `Proquint is Registry, Registrar, ERC721` (+ name/symbol/tokenURI)
src/Config.sol             — abstract core: all constants, errors, events, state mappings, owner
src/ERC721.sol             — abstract: EIP-721 transfer surface + approvals + expiry fee + primary lock
src/Registry.sol           — abstract: primary (reverse registrar), resolver pointers, bytes4-keyed views
src/Registrar.sol          — abstract: business end — commit-reveal, exponential pricing, renewals, burns
src/NodeIndex.sol          — optional adapter: caches `namehash4(id) -> id`, exposes `ownerOfNode`/`resolverOfNode`
src/Resolver.sol           — UniversalResolver: flat `node → key → bytes` storage for any namehash-based system (ENS/.eth, Proquint, .wei, .gwei, etc.), delegation support, ENSIP-10/ENSIP-23 compatibility
```

`Config` is the single shared core — every component reads and writes the same state, so each check
exists exactly once, inline, and there is no cross-contract wiring between core components (no
`setRegistrar`). `Proquint` is the only concrete core contract and the only required deployment.
The core has **zero add-on coupling**: optional layers are external contracts that call the core's
permissionless entry points.

**Supporting contracts:**
- `utils/LibProquint.sol` — encode/decode/normalize/namehash (pure assembly, gas-optimized)
- `NodeIndex.sol` — optional node adapter: `index`/`indexBatch` cache `namehash4(id) -> id`; `ownerOfNode`/`resolverOfNode`/`isApprovedForAll` pass through to the core; `getNode` is pure
- `IProquint.sol` — the full external interface for the deployment (including `FeesWithdrawn`); `INodeSource.sol` — the abstract `ownerOfNode` + `isApprovedForAll` read surface consumed by the resolver (implemented by `NodeIndex`; no ENS dependency)
- `utils/TokenURI.sol` + `utils/Blockies.sol` — fully on-chain SVG artwork + JSON metadata
- `solady/utils/LibZip.sol` — compressed resolver payload support (read-side decompression)

**Deferred composition research — not current scope or a deployment requirement:**
- `src/stake/ReputationStake.sol` is a retained plain-ETH credit/keeper experiment. Stake-backed
  “permanent purchase,” yield, reputation, and auto-pay remain out of scope; public pricing quotes
  and permissionless renewal allow later sidecars without core hooks.
- `src/bridge/**` is a retained one-way L1→L2 ownership-mirror experiment. Bridge choice, authority,
  finality, and recovery stay external and may be composed later.

Historical implementation detail:
- `ReputationStake.sol` — holds plain-ETH credit per ID (depositor-bound `creditOwner`), exposes
  `deposit`/`withdraw`, `registerWithStake` (pays the permissionless `registerReserve` for the
  depositor, after they opt in with `setAcceptsReserves(true)`) and `renewWithStake` (permissionless
  auto-pay: anyone can trigger it; credit is drawn only while the core owner still matches).
  `weightOf(id)` is the reputation weight. See `specs/deferred/stake.md`; the stETH/yield variant is
  archived/deferred (see `specs/scope.md`).

**Bridge research artifact** (`src/bridge/`, see `src/bridge/README.md`):
- `l1/BridgeManager.sol` — standalone routing table (`chainId → adapter/target/extra`), auth via `registry.ownerOfId(id)`
- `l1/OPStackAdapter.sol`, `l1/GenericMessengerAdapter.sol` — pluggable transports implementing `IBridgeAdapter`
- `l2/L2Bridge.sol` + `l2/L2Registry.sol` — authenticate the L1 sender and apply `setOwner` to the L2 mirror
- `common/BridgeMessage.sol` — wire format `abi.encode(uint8 op, bytes4 id, address to)`

## Token States

`Proquint` (via `Registry`/`ERC721`) is a minimal, non-assembly ERC-721. Each token is either its owner's **primary** or part of the owner's
**reserve** (owned but not primary). There is no separate reserve clock — one deadline, `expiry`,
drives ACTIVE / GRACE / PREMIUM / FREE.

| State | Condition | How it enters | How it exits |
|-------|-----------|---------------|--------------|
| **Reserve** | `owner != 0 && primaryOf(owner) != ID` | `transferFrom`, `registerReserve`, `clearPrimary`, `setPrimary` (switch) | `setPrimary`, `rejectReserve`, `cleanReserve`, re-registration after expiry |
| **Primary** | `primaryOf(owner) == ID` | `register`, `registerPremium`, `setPrimary` | `clearPrimary`, `setPrimary` (switch), expiry |

A **primary is transfer-locked**: it cannot be transferred until the owner switches primary with
`setPrimary` or clears it with `clearPrimary`. This is the reverse-registrar equivalent of ENS.

## Registration Flow

1. **`commit(hash)`** — submit `keccak256(abi.encodePacked(ID, secret, recipient, address(this), block.chainid))` (build it with `makeCommitment(id, secret, recipient)`; the digest is bound to this deployment and chain). Wait 25s–25min.
2. **`register(input)`** — reveal & mint as the caller's primary. Caller must have no active primary.
3. **`registerReserve(input, to)`** — reveal & mint into `to`'s reserve. Minting to someone else requires that address to have opted in with `setAcceptsReserves(true)`; you can always mint to yourself. Recipient calls `setPrimary` to activate.
4. **`registerPremium(input, to)`** — re-register an expired name during the premium window with a decaying surcharge; the name becomes `to`'s primary. Minting to someone else requires that address to have opted in with `setAcceptsReserves(true)` (the same consent gate as `registerReserve`); you can always mint to yourself.
5. **`renew(input)`** — extend expiry for a live or in-grace name. Anyone may pay; ownership is unchanged.

`input` layout for the `register*` paths: `bytes1(years) ++ bytes4(id) ++ bytes27(secret)` packed into `bytes32`. `renew` takes `bytes5`: `bytes1(years) ++ bytes4(id)`.

## Pricing

Fixed ETH pricing — **no oracle dependency**.

| Duration | Base Price |
|----------|-----------|
| 1 year | 365 szabo (0.000365 ETH) |
| 2 years | 1,095 szabo (0.001095 ETH) |
| N years | `(2^N − 1) × 365 szabo` |

Rent accrues at **1 szabo/day**; longer commitments grow exponentially. Renewals are priced
marginally — you only pay for the year boundaries the extension newly crosses. Because `remaining`
is floored, renewing **yearly** costs only `≈ 365 szabo` per year (`≈ N × 365 szabo` over N years)
rather than the upfront `(2^N − 1) × 365 szabo` — a deliberate activity discount for coming back
each year; long-term prepayment is intentionally not discounted.

- **Symmetric (palindrome) IDs** (e.g. `babab-babab`): **5× multiplier**
- **Premium period**: linearly decaying surcharge from **65 ETH** to **0** over 65 days

## Cost, Abuse, and Transfer Mechanics

These mechanisms add economic friction and bound specific griefing surfaces. They are **not proof
of personhood or complete Sybil resistance**: an actor can use multiple addresses and transactions.
See [`specs/scope.md`](specs/scope.md) for claims and pricing research requirements.

- **Commit-reveal**: a 25-second minimum delay and recipient-bound digest prevent a copied
  reveal from redirecting a mint to the copier. Independent commitments can still compete for an
  available name. Commitments expire after 25 minutes.
- **Non-refundable commit fee**: 1 szabo per `commit`, swept by `withdraw()`.
- **Transient no-batching guard**: commit and registration/re-entry points require `tload(0) == 0` then `tstore(0, 1)`, preserving the reveal delay. Transfers and renewals remain batchable.
- **Reserve system**: transfers and reserve registrations land in the recipient's reserve. The recipient calls `setPrimary` to make one primary.
- **Receiver-side time fee**: a transfer charges rent off `expiry` inline in `ERC721.transferFrom` (no transfer hooks, no layer hops), computed from the **receiver's** resulting balance (the sender already paid when they registered or received):
  - `count < 12`: flat **7 days**
  - `count >= 12`: **1 day per owned ID** — the `MAX_IDS = 255` balance cap bounds it at **255 days**
  The bound is below the 300-day grace, so a transfer can never consume more than the grace window — even in the worst case the name stays recoverable.
- **No self-transfers**: `from == to` reverts `TransferToSelf` (including safe transfers);
  approvals are not cleared by a rejected transfer. This intentional ERC-721 interoperability
  restriction needs client/marketplace validation; see [`specs/core/edges.md`](specs/core/edges.md).
- **Grace, not a second clock**: if a fee pushes `expiry` into the past, the name enters the normal 300-day grace → 65-day premium → available path. Since the fee cap (255d) is below grace (300d), at least ~45 days of grace always remain — a transfer can never make a name instantly available.
- **One primary per address**: `register`/`registerPremium` enforce that the address has no existing primary (a pointer to a fully-lapsed name self-clears).
- **Balance cap**: max 255 owned IDs per address (primary + reserve), enforced on registration and transfer.
- **Unsolicited mints require consent**: `registerReserve(input, to)` and `registerPremium(input, to)` with `to != msg.sender` both revert `UnsolicitedReserve` unless `to` has opted in (`setAcceptsReserves(true)`), so a balance cannot be filled with junk mints to exhaust the cap — and the premium path (which also writes `to`'s primary) cannot claim a name or a reverse record on someone else's behalf. Minting to yourself never needs consent.
- **Self-healing cap**: `cleanReserve(id)` lets anyone burn a fully-free reserve (a name past `expiry + PREMIUM_END`, already re-registrable), releasing the holder's balance slot. Together with the consent gate this bounds the push-griefing surface; unsolicited ERC-721 transfers remain possible (standard) but cost the sender the token, which the holder can burn with `rejectReserve`/`cleanReserve`.

## Lifecycle Timeline

```
Registration ──────── Expiry ──── Grace (300d) ──── Premium (65d) ──── Available
     │                   │              │                  │                │
     │  owner can use    │  can renew   │  decaying premium│  anyone can    │
     │  & transfer       │  only        │  re-registration │  register      │
```

- **Grace period** (300 days): anyone can still pay to renew; stored resolver records still read, while `ownerOfId` (and `NodeIndex.ownerOfNode`) returns `0` and resolver writes are blocked (`Expired`).
- **Premium period** (65 days): anyone can re-register with a decaying surcharge. The window is airtight — an expired name can't be burned or transferred, so the owner can't skip the premium to reclaim it at base price.
- **After 365 days**: fully available, no premium.

## Primary & Reserve Actions

| Action | Who | When | Effect |
|--------|-----|------|--------|
| `setPrimary` | Token owner | While active | Set/switch primary; the previous primary becomes reserve |
| `clearPrimary` | Token owner | Any time | Unlock the primary for transfer; it becomes reserve |
| `setAcceptsReserves` | Anyone | Any time | Opt in/out of names minted to you by others (`registerReserve` + `registerPremium`) |
| `transferFrom` | Owner/approved | While active, not primary | Move to receiver's reserve (receiver-side fee) |
| `rejectReserve` | Receiver | Active or fully-free | Burn a reserve token, no refund. Blocked during grace/premium so an owner can't skip the premium window |
| `cleanReserve` | Anyone | Fully-free only | Burn a lapsed reserve, releasing the holder's balance slot |

## Universal Resolver

The resolver is **universal** — it works with any bytes32 namehash (ENS/.eth, Proquint, .wei, .gwei, etc.):

- **Flat storage**: `node → key → bytes` — one slot per record, no version history
- **Write API**: `write`, `writeBatch` — overwrite in place
- **Read API**: `readBatch` (decompresses LibZip-prefixed values), direct `records` accessor for raw data
- **Delete API**: `deleteRecord`, `deleteBatch` — removes keys entirely
- **Delegation**: `setDelegate` — set external resolvers for cross-TLD resolution (e.g., .wei, .gwei fixed resolvers)
- **Authorization**: node owner (via `NodeIndex.ownerOfNode`), per-node operator approvals via `approve`, `isApprovedForAll` passthrough, and EIP-173 contract owner fallback
- **ENS compatibility**: `resolve(bytes calldata, bytes calldata request)` for ENSIP-10, `multicall(bytes[])` for ENSIP-23, and `fallback` for any ENS getter-style call
- **Compression**: LibZip `cdCompress`/`flzCompress` with automatic decompression on reads (prefixed with selector `bytes4(keccak256("cdDecompress(bytes)"))` or `bytes4(keccak256("flzDecompress(bytes)"))`)

The resolver accepts **any bytes32 namehash** — it's not specific to Proquint. Nodes are derived on demand via `LibProquint.namehash4(id)` (`Registry.getNode` is pure, no storage), and the optional `NodeIndex` adapter caches `namehash4(id) -> id`. Deploy wires it as `new UniversalResolver(address(new NodeIndex(address(proquint))))`, so the resolver's `INodeSource` is the adapter, not the core. The `node` value is only the ENS-compatible **namehash format** used by ENS JS/wallet layers; Proquint is not an ENS deployment and never calls the ENS registry.

## Build & Test

```shell
forge build
forge test -v                 # 305 tests: 295 unit + 10 fork
forge test --gas-report
cd dapp && npm run lint && npm run build  # UI checks; no automated dapp tests yet
```

## License

WTFPL.ETH / MIT
