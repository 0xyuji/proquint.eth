# X-Ray Report

> **Archived snapshot (16/09/26, commit `61601ee`).** This report predates open reserve
> delivery and the balance-funded rejection policy. Its entry points and invariants are
> not a specification for the current contracts; use `specs/scope.md` and `src/` instead.

> Proquint Name System | 1281 nSLOC | 61601ee (`bridge`) | Foundry | 16/09/26

---

## 1. Protocol Overview

**What it does:** A human-readable, pronounceable 4-byte naming system implemented as ERC-721 NFTs with commit-reveal registration, exponential pricing, time-fee transfers, and cross-chain L2 resolution mirroring.

- **Users**: Registrants who commit-reveal to mint proquint names; recipients of reserve registrations; name resolvers via the Universal Resolver
- **Core flow**: `commit(hash)` → wait 25s–25min → `register(input)` → name becomes caller's primary ERC-721 token with ENS-compatible namehash
- **Key mechanism**: Single monolithic contract (`Proquint is Registry, Registrar, ERC721`) sharing `Config` state — no cross-contract calls between components; exponential pricing `(2^yrs - 1) × 0.000365 ETH` with 5× twin multiplier; receiver-side time fee on transfers
- **Token model**: ERC-721 NFTs (one per proquint ID); names are either *primary* (transfer-locked) or *reserve* (transferable); lifecycle: ACTIVE → GRACE (300d) → PREMIUM (65d) → FREE
- **Admin model**: Single `owner()` (ERC-173) — can `withdraw()` fees, `setDefaultResolver()`, `setTokenURI()`, `transferOwnership()`. No timelock, no multisig, no pause. Bridge has separate owner.

For a visual overview of the protocol's architecture, see the [architecture diagram](architecture.svg).

### Contracts in Scope

| Subsystem | Key Contracts | nSLOC | Role |
|-----------|--------------|------:|------|
| Core (monolith) | Config, ERC721, Registry, Registrar, Proquint | 487 | Shared state, ERC-721 transfer surface, primary/resolver registry, commit-reveal registration + pricing |
| Universal Resolver | Resolver (UniversalResolver) | 195 | ENS-compatible flat `node→key→bytes` storage with delegation, compression, auth |
| Bridge L1 | BridgeManager, OPStackAdapter, GenericMessengerAdapter, BridgeMessage | 107 | L1 routing table, pluggable transport adapters, wire format |
| Bridge L2 | L2Bridge, L2Registry | 127 | Authenticate L1 messages, minimal `id→owner` mirror |
| Utils | LibProquint, TokenURI, Blockies | 365 | Encode/decode/normalize/namehash (assembly), on-chain SVG + metadata |

### How It Fits Together

**The core trick:** A single concrete contract (`Proquint`) diamond-inherits three abstract components (`Registry`, `Registrar`, `ERC721`) that all share `Config`'s storage, so every state check exists exactly once, inline, with zero cross-contract calls.

### Commit-Reveal Registration

```
User
├─ commit(hash)                          ← 1 szabo fee; noBatching tstore guard
│   *stores commitments[hash] = block.timestamp*
│
└─ register(input)                       ← 25s–25min later; noBatching
    ├─ _consumeCommitment()              *verifies timing window, deletes commitment*
    ├─ availability gate                 *require(now >= expiryOf[id] + PREMIUM_END)*
    ├─ reclaim-if-lapsed                 *clear prev owner's balance/approval/primary*
    ├─ _expiryOf / _ownerOf / _resolverOf / _idsByNode write
    └─ _refundExcess()                   *SafeTransferLib.safeTransferETH(excess)*
```

### Transfer with Time Fee

```
Owner/Approved
└─ transferFrom(from, to, tokenId)
    ├─ PrimaryLocked check               *_primary[from] != tokenId*
    ├─ Expired check                     *_expiryOf[tokenId] > now*
    ├─ fee = count < 12 ? 7d : count*1d  *count = receiver's resulting balance*
    ├─ _expiryOf[tokenId] -= fee         *deducts time, may push into grace*
    └─ ownership + balance update
```

### Premium Re-Registration

```
User
└─ registerPremium(input, to)
    ├─ require prev_ != 0 && prev <= now  *name must be expired*
    ├─ require now ∈ [premiumStart, premiumStart + 65d)
    ├─ premium = 65 ETH × remaining/65d   *linear decay*
    ├─ reclaim prev owner unconditionally
    └─ mint to `to` as primary
```

### L1 → L2 Bridge

```
Name Owner / Manager Owner
└─ BridgeManager.bridge(id, chainId, to)
    ├─ auth: registry.ownerOfId(id) or manager.owner
    ├─ Adapter.send(payload)              *abi.encode(OP_SET_OWNER, id, to)*
    └─ L1 Messenger → L2 Messenger → L2Bridge.onL1Message()
                                          └─ L2Registry.setOwner(id, to)
```

---

## 2. Threat & Trust Model

### Protocol Threat Profile

> Protocol classified as: **Name Registry / NFT** with **Bridge** characteristics

Detection signals: ERC-721 token with commit-reveal registration, namehash-based resolution, pricing mechanics, cross-chain L1→L2 bridge with authenticated message passing. No oracle dependency, no lending, no AMM.

### Actors & Adversary Model

| Actor | Trust Level | Capabilities |
|-------|-------------|-------------|
| Owner (Proquint) | Trusted | `withdraw()` all ETH, `setDefaultResolver`, `setTokenURI`, `transferOwnership` — all instant, no timelock. Cannot mint, cannot modify names or expiries directly. |
| Owner (BridgeManager) | Trusted | `setChain`/`removeChain` (bridge routing), `transferOwnership`, can call `bridge()` for any name. All instant. |
| Owner (L2Bridge) | Trusted | `setMessenger`, `setL1Sender`, `setL1ChainId`, `setRegistry`, `transferOwnership` — all instant. Can redirect message authentication. |
| Owner (L2Registry) | Trusted | `setBridge`, `transferOwnership` — controls who can write the L2 mirror. |
| User (Registrant) | Bounded (commit-reveal + payment) | Register/renew/transfer/burn names; set primary/resolver; write resolver records for owned nodes. |
| L2 Messenger | Bounded (canonical messenger) | Relay authenticated L1 messages to L2Bridge. |

**Adversary Ranking** (ordered by threat level):

1. **Front-running attacker** — Monitors mempool for `register` reveals to front-run with their own registration using the visible `id`; commit-reveal exists specifically to counter this.
2. **Commitment sniper** — Watches for expired commitments to predict which names will be registered; 25-minute expiry limits the window.
3. **Compromised owner** — Can drain all collected ETH via `withdraw()` and redirect default resolver; no timelock on any admin action.
4. **Bridge message forger** — Attempts to inject fake `setOwner` messages into the L2 mirror; authenticated by messenger + L1 sender checks.
5. **Transfer fee exploiter** — Manipulates receiver balance counts to game the transfer time fee schedule.

See [entry-points.md](entry-points.md) for the full permissionless entry point map.

### Trust Boundaries

- **Owner → Protocol ETH** — No timelock; `withdraw()` (Registrar.sol:262) sends the entire contract balance to `_owner` instantly. The single worst instant action is full fund extraction.

- **Proquint ↔ UniversalResolver** — Resolver reads `registry.ownerOfNode(node)` for auth (Resolver.sol:73–74); if the registry lies about ownership, resolver records can be written by unauthorized parties. Both contracts are immutable (no proxy), so the boundary is fixed at deployment.

- **L1 → L2 Bridge** — L2Bridge trusts `msg.sender == l2Messenger` AND `xDomainMessageSender() == l1Sender` (`L2Bridge.onL1Message`). The L2Bridge owner can change both `l2Messenger` and `l1Sender` instantly — compromised L2Bridge owner can redirect authentication to an attacker-controlled source.

- **BridgeManager → Adapters** — Adapters are immutable (constructors pin the messenger) but the manager's `setChain` can swap adapter addresses instantly. A compromised manager owner can route bridge calls through a malicious adapter.

### Key Attack Surfaces

- **Commit-reveal timing window and `noBatching` bypass** &nbsp;[[G-7](invariants.md#g-7), [G-8](invariants.md#g-8), [I-6](invariants.md#i-6)] — The `noBatching` modifier uses `tload(0)/tstore(0,1)` (`Registrar.noBatching`); worth confirming this prevents all batching vectors including `delegatecall` contexts and multicall wrappers that share transient storage.

- **Transfer fee arithmetic and expiry underflow** &nbsp;[[I-7](invariants.md#i-7), [I-3](invariants.md#i-3)] — `_expiryOf[tokenId] -= fee` (`ERC721.transferFrom`) uses unchecked-adjacent subtraction on a uint64; worth tracing whether a fee exceeding remaining expiry underflows or correctly wraps into grace. The `Expired` guard in `transferFrom` ensures `_expiryOf > now`, but the subtraction result is not checked against `now`.

- **Reclaim path state clearing in `register`/`registerReserve`/`registerPremium`** &nbsp;[[I-1](invariants.md#i-1), [I-2](invariants.md#i-2)] — Three separate reclaim code paths (`Registrar.register`, `registerReserve`, `registerPremium`) each independently clear `_approvals`, `_primary`, `_balanceOf`, and conditionally `_totalSupply`. Worth confirming all three are symmetric and that no path leaves stale approval or balance state.

- **`safeTransferFrom` callback reentrancy** &nbsp;[[G-10](invariants.md#g-10)] — `ERC721.safeTransferFrom` calls `onERC721Received` on the receiver AFTER all state updates. No reentrancy guard exists; worth checking whether re-entering `commit`/`register` during the callback can manipulate state, given `noBatching` only guards same-transaction batching.

- **L2Bridge owner can redirect authentication** &nbsp;[[G-17](invariants.md#g-17), [G-18](invariants.md#g-18)] — `setMessenger`, `setL1Sender`, `setL1ChainId` are all instant admin setters on `L2Bridge`. Worth confirming the trust assumptions around L2Bridge ownership, since a compromised key can forge arbitrary L2 mirror state.

- **Premium window precision and boundary conditions** &nbsp;[[I-11](invariants.md#i-11), [E-2](invariants.md#e-2)] — `Registrar.registerPremium` uses `block.timestamp > premiumStart && block.timestamp < premiumStart + PREMIUM_PERIOD` (half-open) while `Registry.expiry` uses `>=` for the free check. Worth confirming there is no dead second between premium end and free registration where neither path applies.

- **Bridge payload replay and future opcode expansion** &nbsp;[[X-4](invariants.md#x-4)] — `BridgeMessage.encodeSetOwner` carries no nonce/timestamp. Currently harmless since `setOwner` is idempotent. Worth noting for any future opcode additions — the `BadOp` guard (`L2Bridge._apply`) rejects unknown opcodes, but doesn't protect against replay of valid ones.

- **Resolver delegation to untrusted contracts** — `UniversalResolver.setDelegate` lets a node owner point resolution at any arbitrary contract. `UniversalResolver._delegateResolve` calls `IResolver(delegate).resolve("", request)` with a try/catch that silently returns `""` on failure. Worth tracing whether a malicious delegate can cause unexpected behavior beyond returning bad data.

- **`_contractOwner` EIP-7702 detection** — `UniversalResolver._contractOwner` checks for the EIP-7702 delegate prefix (`0xef01`) before calling `IERC173(o).owner()`. Worth confirming the 2-byte check is sufficient and that an EOA with `0xef01` code prefix but no valid `owner()` doesn't cause unexpected auth delegation.

### Protocol-Type Concerns

**As a Name Registry / NFT:**
- Namehash computation in `LibProquint.namehash4` writes to memory at `0x00` and `0x20` — shared scratch space in assembly. Worth confirming no caller reads those slots after the call in the same context.
- `normalize()` reorders halves so `dabab-babab == babab-dabab`. Worth confirming all user-facing entry points normalize before lookup — `Registrar.renew` normalizes its `bytes5` input after `bytes4(input << 8)`; that extraction should be traced.

**As a Bridge:**
- One-way only (L1→L2, per spec). No L2→L1 path exists. `L2Registry` is a pure mirror with no expiry tracking — stale entries are corrected by re-bridging.
- Adapter contracts (`OPStackAdapter`, `GenericMessengerAdapter`) gate `send()` on an immutable `manager`, so only an authorized `BridgeManager.bridge` call can reach the transport; the L2 side additionally authenticates the L1 sender.

### Temporal Risk Profile

**Deployment & Initialization:**
- Constructor tombstones (`Config` constructor) are one-shot: `_expiryOf[NULL_ID] = _expiryOf[CONTROL_ID] = type(uint64).max`. If deployment fails partway, these sentinels might not be set. Since this is a non-proxy constructor, partial deployment reverts the entire transaction — safe.
- `defaultResolver` starts as `address(0)`. Names registered before `setDefaultResolver()` get `_resolverOf[tokenId] = address(0)` — their resolver records are unwritable until the owner calls `setResolverForId(id, addr)`.
- BridgeManager, L2Bridge, L2Registry are separate deployments — deployment ordering matters. L2Registry needs `setBridge(l2Bridge)` before bridge messages can be applied.

### Composability & Dependency Risks

**Dependency Risk Map:**

> **Solady SafeTransferLib** — via `Registrar._refundExcess()` and `withdraw()`
> - Assumes: `safeTransferETH` reverts on failure
> - Validates: N/A (Solady handles internally)
> - Mutability: Immutable (library linked at compile time)
> - On failure: revert (ETH send fails → entire tx reverts)

> **Solady LibZip** — via `UniversalResolver._getLocal()`
> - Assumes: compressed data prefixed with known selectors decompresses correctly
> - Validates: prefix selector check (`UniversalResolver._getLocal`)
> - Mutability: Immutable (library)
> - On failure: a malformed payload is caught by the external `decompress` self-call and falls back to the raw bytes

> **L1/L2 CrossDomainMessenger** — via `OPStackAdapter.send()` / `L2Bridge.onL1Message()`
> - Assumes: messenger faithfully relays messages and `xDomainMessageSender()` returns authentic L1 sender
> - Validates: sender check + xDomainMessageSender check (`L2Bridge.onL1Message`)
> - Mutability: OP Stack canonical messenger — upgradeable by L2 governance
> - On failure: message not relayed; L2 mirror stale but L1 unaffected

**Token Assumptions:**
- ETH only — no ERC-20 interactions in the core protocol. No fee-on-transfer, no rebasing concerns.

---

## 3. Invariants

> ### 📋 Full invariant map: **[invariants.md](invariants.md)**
>
> A dedicated reference file contains the complete invariant analysis — do not look here for the catalog.
>
> - **24 Enforced Guards** (`G-1` … `G-24`) — per-call preconditions with `Check` / `Location` / `Purpose`
> - **12 Single-Contract Invariants** (`I-1` … `I-12`) — Conservation, Bound, Ratio, StateMachine, Temporal
> - **4 Cross-Contract Invariants** (`X-1` … `X-4`) — caller/callee pairs that cross scope boundaries
> - **3 Economic Invariants** (`E-1` … `E-3`) — higher-order properties deriving from `I-N` + `X-N`
>
> Every inferred block cites a concrete Δ-pair, guard-lift + write-sites, state edge, temporal predicate, or NatSpec quote. The **On-chain=No** blocks are the high-signal ones — each is simultaneously an invariant and a potential bug. Attack-surface bullets above cross-link directly into the relevant blocks (e.g. `[X-4]`, `[I-7]`).

---

## 4. Documentation Quality

| Aspect | Status | Notes |
|--------|--------|-------|
| README | Present | `README.md` — comprehensive architecture, token states, registration flow, pricing, lifecycle, transfer mechanics |
| NatSpec | ~132 annotations | Good coverage on public functions and storage vars; all abstract components documented |
| Spec/Whitepaper | Missing | No formal spec beyond README; bridge has `src/bridge/README.md` with invariants stated |
| Inline Comments | Adequate | Assembly blocks in LibProquint well-commented; lifecycle gates explained inline; `forge-lint` annotations present |

---

## 5. Test Analysis

| Metric | Value | Source |
|--------|-------|--------|
| Test files | 8 | File scan (always reliable) |
| Test functions | 202 | File scan (always reliable) |
| Line coverage | Pending | Coverage tool (requires compilation) |
| Branch coverage | Pending | Coverage tool (requires compilation) |

### Test Depth

| Category | Count | Contracts Covered |
|----------|-------|-------------------|
| Unit | 195 | Proquint, Registrar, Resolver, LibProquint, CrossProquint, Bridge, TokenURI |
| Stateless Fuzz | 7 | LibProquint, CrossProquint (property-based encode/decode/normalize) |
| Stateful Fuzz (Foundry) | 0 | none |
| Stateful Fuzz (Echidna) | 0 | none |
| Stateful Fuzz (Medusa) | 0 | none |
| Formal Verification (Certora) | 0 | none |
| Formal Verification (Halmos) | 0 | none |
| Formal Verification (HEVM) | 0 | none |
| Fork | 0 | none |

### Gaps

- **No stateful fuzz testing** — the registration lifecycle (commit → register → transfer → renew → expire → premium re-register) has complex multi-step invariants (balance conservation, primary lock, expiry monotonicity) that are prime candidates for Foundry invariant tests or Echidna/Medusa campaigns.
- **No formal verification** — the assembly-heavy `LibProquint` encode/decode/normalize functions and the unchecked arithmetic in pricing/fee calculations would benefit from Halmos or HEVM verification.
- **No fork tests** — bridge adapter interactions with actual L1/L2 messenger contracts are untested against live infrastructure.

---

## 6. Developer & Git History

> Repo shape: normal_dev — 5 source-touching commits over 1203 days (2023-05-26 → 2026-09-10). Analyzed branch: `bridge` at `61601ee`.

### Contributors

| Author | Commits | Source Lines (+/-) | % of Source Changes |
|--------|--------:|--------------------|--------------------:|
| 0xc0de4c0ffee | 5 | +4082 / -0 | 100% |

### Review & Process Signals

| Signal | Value | Assessment |
|--------|-------|------------|
| Unique contributors | 1 | Single-developer |
| Merge commits | 0 of 9 (0%) | No merge commits — no peer review evidence |
| Repo age | 2023-05-26 → 2026-09-10 | ~3.3 years |
| Recent source activity (30d) | 1 commit | Late burst — major refactor (2407 lines) before audit |
| Test co-change rate | 100% | Every source commit includes test changes |

### File Hotspots

| File | Modifications | Note |
|------|-------------:|------|
| src/Proquint.sol | 4 | Core contract — high churn, prioritize review |
| src/Registrar.sol | 1 | New in latest commit — entire business logic is unreviewed fresh code |
| src/Registry.sol | 1 | New in latest commit |
| src/Resolver.sol | 1 | New in latest commit |

### Security-Relevant Commits

| SHA | Date | Subject | Score | Key Signal |
|-----|------|---------|------:|------------|
| ad299c3 | 2026-02-15 | WIP | 13 | adds 56 runtime guards + access control changes + spans 2 security domains |
| 60ab2a5 | 2026-02-27 | refresh dapp & contract fix | 12 | bug fix + loosens access control + 2194 lines changed |
| 61601ee | 2026-09-10 | wip | 10 | rewrites access control + 4 security domains + 2407 lines — latest, unreviewed |

### Dangerous Area Evolution

| Security Area | Commits | Key Files |
|--------------|--------:|-----------|
| access_control | 4 | Proquint.sol, Registrar.sol, Registry.sol, Resolver.sol |
| fund_flows | 2 | IProquint.sol, Registrar.sol, Resolver.sol |
| oracle_price | 1 | Registrar.sol |
| state_machines | 1 | Registrar.sol |

### Forked Dependencies

| Library | Path | Upstream | Status | Notes |
|---------|------|----------|--------|-------|
| Solady | lib/solady | Solady | Submodule | Pragma versions include `>=0.6.0 <0.9.0` and `>=0.6.12` — wider ranges than typical upstream |

### Security Observations

- **100% single-developer** — 0xc0de4c0ffee authored every commit; zero external review signal.
- **No merge commits** — all direct pushes; no evidence of code review process.
- **Late 2407-line refactor** — commit `61601ee` (2026-09-10) rewrites access control, fund flows, oracle-price, and state-machine code in a single commit titled "wip" — spans 4 security domains.
- **Score-10+ commit is HEAD** — the latest commit has the highest unreviewed risk signal (13 source files, 2407 lines, 4 security domains).
- **All business logic is new** — Registrar, Registry, Resolver, bridge subsystem all appeared or were fully rewritten in the last two commits.
- **Test co-change rate 100%** — every source commit includes corresponding test changes (measures file co-modification, not coverage).

### Cross-Reference Synthesis

- **Registrar.sol is the #1 hotspot AND highest attack-surface density** — all top attack surfaces (transfer fee arithmetic, reclaim state clearing, premium window, commit-reveal) route through it; entirely rewritten in the score-10 latest commit.
- **Bridge subsystem is entirely new code** — appeared in `61601ee` with no prior iteration; L2Bridge admin setters (5 instant setters, no timelock) warrant scrutiny alongside the "no nonce" design choice (X-4).
- **Single-developer + no review + late major refactor** → the entire codebase should be treated as first-review code rather than mature code.

---

## X-Ray Verdict

**FRAGILE** — Single-developer protocol with no peer review, no timelock on admin actions, unit tests exist but no stateful fuzz or formal verification.

**Structural facts:**
1. 1281 nSLOC across 5 subsystems (core monolith, resolver, bridge L1, bridge L2, utils); 15 protocol-authored contracts
2. 202 test functions across 8 test files with 7 fuzz functions; no stateful fuzz, no formal verification
3. 100% single-developer (0xc0de4c0ffee); 0 merge commits; latest commit is a 2407-line refactor spanning 4 security domains
4. No timelock, no multisig, no pause on any admin function across 4 separate owner roles (Proquint, BridgeManager, L2Bridge, L2Registry)
5. Fixed ETH pricing with no oracle dependency; all state-changing functions are non-upgradeable (no proxy pattern)
