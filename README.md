# Proquint Name System

Human-readable, pronounceable 4-byte identifiers as ERC-721 NFTs with an on-chain registry.

A **proquint** encodes 4 bytes (`bytes4`) into an 11-character label like `babab-dabab` using a consonant-vowel pattern (CVCVC-CVCVC). IDs are **normalized** so the smaller half always comes first — `dabab-babab` and `babab-dabab` resolve to the same token. Two IDs are reserved forever via max-expiry constructor records: `0x00000000` is the unowned null/blank tombstone (never mintable), and `0xffffffff` is the control NFT — holding it means holding admin rights.

## Architecture

```
src/Inbox721.sol           — ERC-721 ownership, transfer rules, inbox state machine and bytes4 views
src/Registry.sol           — ENS-style ownership, expiry, resolver defaults and root controls
src/Registrar.sol          — commit-reveal registration, premium registration, renewals, burns and refunds
src/Resolver.sol           — UniversalResolver: flat `node → key → bytes` storage for any namehash-based system (ENS/.eth, Proquint, .wei, .gwei, etc.), delegation support, ENSIP-10/ENSIP-23 compatibility
```

**Supporting contracts:**
- `utils/LibProquint.sol` — encode/decode/normalize/namehash (pure assembly, gas-optimized)
- `IProquint.sol` / `IRegistry.sol` — Registry interface + bytes32 registry interface for resolver integration
- `utils/TokenURI.sol` + `utils/Blockies.sol` — fully on-chain SVG artwork + JSON metadata
- `LibZip.sol` — compressed resolver payload support

## Token States

Each token is in exactly one state:

| State | Condition | How it enters | How it exits |
|-------|-----------|---------------|--------------|
| **Inbox** | `inboxExpiry != 0` | `transferFrom`, `registerInbox`, `moveToInbox`, `claimInboxAsPrimary` | `claimInbox`, `rejectInbox`, `cleanInbox` |
| **Primary** | `_primary[owner] == id` | `register`, `registerPremium`, `claimInbox`, `claimInboxAsPrimary` | `moveToInbox`, `transferFrom`, `burn` |

## Registration Flow

1. **`commit(hash)`** — submit `keccak256(ID, secret, recipient)`. Wait 25s–25min.
2. **`register(input)`** — reveal & mint as the caller's primary. Caller must have no active primary.
3. **`registerInbox(input, to)`** — reveal & mint into `to`'s inbox. Recipient must `claimInbox` to activate.
4. **`registerPremium(input, to)`** — re-register an expired name during the premium window with a decaying surcharge.
5. **`renew(input)`** — extend expiry for any active name.

`input` layout: `bytes1(years) ++ bytes4(id) ++ bytes27(secret)` packed into `bytes32`.

## Pricing

Fixed ETH pricing — **no oracle dependency**.

| Duration | Base Price |
|----------|-----------|
| 1 year | 0.00024 ETH |
| 2 years | 0.00072 ETH |
| N years | `(2^N - 1) × 0.00024 ETH` |

- **Symmetric (palindrome) IDs** (e.g. `babab-babab`): **5× multiplier**
- **Refund rate**: 0.00002 ETH per remaining whole month
- **Twin refund rate**: symmetric IDs refund at the same 5× monthly rate
- **Premium period**: linearly decaying surcharge from **65 ETH** to **0** over 65 days (50% paid to the previous owner)

## Anti-Sybil & Transfer Mechanics

- **Commit-reveal**: 25-second minimum delay prevents front-running. Commitments expire after 25 minutes.
- **Transient no-batching guard**: commit and registration/re-registration entry points require `tload(0) == 0` and then `tstore(0, 1)`, preserving the reveal delay. Transfers and renewals remain batchable; every transfer still pays its expiry-time penalty.
- **Inbox system**: all transfers and inbox registrations land in the recipient inbox — not directly as primary. Recipient must explicitly `claimInbox`.
- **Transfer penalty**: every transfer, `moveToInbox`, or inbox swap subtracts **7 days** from expiry.
- **Decaying inbox duration**: first inbox item gets 42 days pending period; subsequent items approach 7 days (linear decay over the inbox cap). Discourages inbox spam.
- **One primary per address**: `register` and `claimInbox` enforce that the address has no existing primary name.
- **Inbox cap**: max 45 pending items per address.

## Lifecycle Timeline

```
Registration ──────── Expiry ──── Grace (300d) ──── Premium (65d) ──── Available
     │                   │              │                  │                │
     │  owner can use    │  can renew   │  decaying premium│  anyone can    │
     │  & transfer       │  only        │  re-registration │  register      │
```

- **Grace period** (300 days): owner can still renew, record still resolves.
- **Premium period** (65 days): anyone can re-register with a decaying surcharge (50% goes to old owner).
- **After 365 days**: fully available, no premium.

## Inbox Actions

| Action | Who | When | Effect |
|--------|-----|------|--------|
| `claimInbox` | Receiver | Before inbox expiry | Inbox → Primary |
| `moveToInbox` | Owner | While active | Primary → Inbox (with penalty) |
| `claimInboxAsPrimary` | Owner of active primary | Before inbox expiry | Inbox primary swap with penalty |
| `rejectInbox` | Receiver | Before inbox expiry | Burn + refund receiver |
| `cleanInbox` | Anyone | After inbox expiry + 7d | Burn + reward split |

## Universal Resolver

The resolver is **universal** — it works with any bytes32 namehash (ENS/.eth, Proquint, .wei, .gwei, etc.):

- **Flat storage**: `node → key → bytes` — one slot per record, no version history
- **Write API**: `write`, `writeBatch` — overwrite in place
- **Read API**: `readBatch` (decompresses LibZip-prefixed values), direct `records` accessor for raw data
- **Delete API**: `deleteRecord`, `deleteBatch` — removes keys entirely
- **Delegation**: `setDelegate` — set external resolvers for cross-TLD resolution (e.g., .wei, .gwei fixed resolvers)
- **Authorization**: node owner, per-node operator approvals via `approve`, Registry `isApprovedForAll`, and EIP-173 contract owner fallback
- **ENS compatibility**: `resolve(bytes calldata, bytes calldata request)` for ENSIP-10, `multicall(bytes[])` for ENSIP-23, and `fallback` for any ENS getter-style call
- **Compression**: LibZip `cdCompress`/`flzCompress` with automatic decompression on reads (prefixed with selector `bytes4(keccak256("cdDecompress(bytes)"))` or `bytes4(keccak256("flzDecompress(bytes)"))`)

The resolver accepts **any bytes32 namehash** — it's not specific to Proquint. During registration, the system stores the ENS-compatible namehash via `LibProquint.namehash4(id)`, but the resolver itself works with any namehash-based naming system.

## Build & Test

```shell
forge build
forge test -v
forge test --gas-report
```

## License

WTFPL.ETH / MIT
