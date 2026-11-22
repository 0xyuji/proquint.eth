# Proquint — Specifications

Per-module specifications for the Proquint Name System. Each file documents one module's
responsibility, public API, invariants, errors/events, and integration points.

| Spec | Module | Source |
| --- | --- | --- |
| [`config.md`](config.md) | Shared core | `src/Config.sol` |
| [`erc721.md`](erc721.md) | Token surface | `src/ERC721.sol` |
| [`registry.md`](registry.md) | Name domain | `src/Registry.sol` |
| [`registrar.md`](registrar.md) | Business end | `src/Registrar.sol` |
| [`proquint.md`](proquint.md) | Deployment | `src/Proquint.sol` |
| [`resolver.md`](resolver.md) | Metadata records | `src/Resolver.sol` |
| [`namehash.md`](namehash.md) | Node format, `INodeSource`, `NodeIndex` adapter | `src/INodeSource.sol`, `src/NodeIndex.sol` |
| [`utils.md`](utils.md) | Encoding / metadata | `src/utils/*.sol` |
| [`bridge.md`](bridge.md) | L1→L2 mirror | `src/bridge/**` |
| [`stake.md`](stake.md) | External stake/reputation sidecar | `src/stake/**` |
| [`gas.md`](gas.md) | Gas: applied work, measurements, core-vs-add-on map, options | `src/**` |
| [`scope.md`](scope.md) | Current core scope, non-claims, deferred composition, research order | — |
| [`design.md`](design.md) | Whole-design map, bytes4 core boundary, scope tiers/placement, decision log | — |
| [`design-review.md`](design-review.md) | Evidence, research questions, threat model, Registrar extraction cost, gates | — |
| [`attendance.md`](attendance.md) | Paid-renewal premise, year-boundary math, immutable-core risk | — |
| [`research/core-footnotes.md`](research/core-footnotes.md) | Removed and externalized designs (historical only) | — |

## System overview

One deployment: `Proquint is Registry, Registrar, ERC721`, all on the shared `Config` core.
`Config` holds every constant, error, event, and state mapping, plus the shared ERC-173 owner, so
the three components read and write the same storage and there are **no cross-contract calls**
between core components and **no core virtuals/overrides** — each function is defined exactly once
(only the external `NodeIndex` adapter overrides `INodeSource`).
The core is **bytes4/tokenId-keyed and stores no namehash data**; `getNode(bytes4)` is pure, and
ENS node lookups live in the optional `NodeIndex` adapter (`src/NodeIndex.sol`).
The core has zero add-on coupling. Stake/permanent-buy and bridge work are retained composability
experiments, not current scope or deployment requirements. See [`scope.md`](scope.md).

Full design map and decision log: [`design.md`](design.md).

## Architecture

```
                    ┌──────────────────────── Proquint (deployed) ────────────────────────┐
                    │  Registry            Registrar              ERC721                  │
                    │  primary/resolver    commit-reveal          transferFrom/safe…      │
                    │  bytes4 views        pricing/premium/renew  approvals               │
                    └───────────────────────────────┬────────────────────────────────────┘
                                                    │ shared
                                              ┌─────┴─────┐
                                              │  Config   │  constants · errors · events · state · owner
                                              └───────────┘

  UniversalResolver (separate)  ← reads node owner via NodeIndex → core (getNode stays pure)
  deferred experiments:
    BridgeManager + adapters (L1) → L2Bridge + L2Registry (L2 mirror)
    ReputationStake (external sidecar, src/stake) → calls registerReserve / renew
```

### Global invariants

1. `sum(balanceOf) == totalSupply` — the zero address holds no tokens (`balanceOf(0)` reverts).
2. A token is its owner's **primary** iff `_account[owner].primary == tokenId`; a primary is transfer-locked.
3. A name is **available** iff `expiry(bytes4) == 0` (never registered, burned, or at/past
   `expiry + PREMIUM_END`).
4. Node views live in the adapter: the core stores no namehash index. `NodeIndex.idOf[namehash4(ID)]`
   caches the `id` (permissionless, idempotent, never invalidated) while `ownerOfNode`/`resolverOfNode`
   always read owner/expiry live from the core.
5. `NULL_ID` (`0x00000000`) and `CONTROL_ID` (`0xffffffff`) are max-expiry tombstones: never
   tokens, never registerable.
6. A mint to a non-self recipient — `registerReserve` or `registerPremium` — requires that
   recipient's opt-in (`_account[to].accepts`); a fully-free reserve is burnable by anyone
   (`cleanReserve`), so the `MAX_IDS` balance cap is self-healing.

### Lifecycle

```
ACTIVE   now < expiry
GRACE    expiry <= now < expiry + 300d          owner may renew; stored records still read
PREMIUM  expiry + 300d < now < expiry + 365d   anyone may re-register with decaying surcharge
FREE     now >= expiry + 365d                    available; expiry() reads 0
```

### Conventions

- `id` = raw user input (`bytes4`, pre-normalization); `ID` = normalized canonical value;
  `tokenId = uint256(uint32(ID))`.
- Errors are declared on `Config`; reference them as `Config.<Error>.selector`.
- Token IDs are always `uint256(uint32(ID))`.
