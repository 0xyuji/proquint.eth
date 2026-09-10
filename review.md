# Proquint Name System — Immutable Protocol Review

**Scope:** `README.md`, the complete current `src/` tree, and the current Foundry tests.

**Design constraint:** this is a prototype for a hard, immutable ID protocol. The deployed core should not be upgradeable later. The review therefore preserves the intentional inbox/primary/state-machine design and focuses on making its rules complete, explicit, difficult to game, and safe before deployment.

**Important:** this document is a design/security review, not an audit or a proof of security.

---

## 1. Executive conclusion

The current architecture has a coherent product idea:

- a finite canonical ID space;
- deterministic Proquint labels;
- paid registration with commit-reveal;
- one primary ID per address;
- inbox-based transfers and gifts;
- expiry, grace, premium replacement, and cleanup rules;
- optional resolver records.

The design is **not a proof-of-personhood or strong Sybil-resistant system**. It is better described as an **economic anti-abuse and anti-front-running system**. An actor can still create unlimited addresses. The protocol can make abuse expensive, bounded, and recoverable, but it cannot infer that multiple addresses belong to different humans without an external identity assumption.

The previous recommendation to remove the inbox and primary policy was too aggressive for the stated product goal. Those rules should remain if they are core product invariants. They should be made explicit and centralized instead of being removed.

### Most important review correction

The previous version of this review incorrectly described the transfer penalty as a reachable expiry-underflow vulnerability. `expiry` is an **absolute Unix timestamp**, not a remaining-duration counter. On a normal production chain, an expiry around the current timestamp is approximately `1.7 billion`, so subtracting seven days (`604,800`) remains a positive absolute timestamp.

Therefore, an ID with fewer than seven days remaining does **not** normally wrap to a huge future timestamp. The operation instead moves its absolute expiry into the past. That creates a product-state question, not the previously claimed critical arithmetic exploit:

- should a transfer/shelve/swap near expiry be allowed and immediately expire the ID?
- or should the operation revert unless the penalty can be paid while keeping the ID active?

The contract should make that policy explicit. With the current 300-day grace period, an ID whose expiry is moved into the past is not permanently lost: transfers already reject records with `expiry <= block.timestamp`, while renewal remains available during grace. The remaining design question is whether the resulting expired inbox state is acceptable UX. The former review severity was wrong.

---

## 2. What is actually immutable today?

The contracts are not proxy-upgradeable, but the protocol configuration is still mutable through privileged setters:

| Mutable control | Current path | Security meaning |
|---|---|---|
| Registrar | `Registry.setRegistrar` | Control owner can replace all registration/mint/burn business logic |
| Default resolver | `Registry.setDefaultResolver` | Control owner can redirect default resolution |
| Token URI generator | `Registry.setTokenURI` | Control owner can change metadata/artwork |
| Registrar registry | `Registrar.setRegistry` | Registrar owner can point the business logic at another registry |
| Control owner | `Registry.transferOwnership` | Control owner can change all registry-level authority |
| Registrar owner | `Registrar.transferOwnership` | Registrar owner controls withdrawals and registry pointer |
| Resolver managers | Per-name owners | Intended user-level mutability |

Therefore the current system is **non-proxy but admin-mutable by design**. The decision for this protocol:

- The **core registry logic is immutable** — the deployed `Registry`/`Inbox721` state machine cannot be upgraded.
- The **Registrar, default resolver, and metadata generator are intentionally replaceable** by the control owner. They are operational modules around the immutable core, not part of the hard ID rules.
- No configuration lock is added. Freezing pointers would add state and one-way failure modes (a broken registrar could never be replaced) without protecting the core invariant set.

The accepted risk: a compromised control owner can install a malicious registrar, and the registry authorizes the configured registrar to call registration and burn callbacks. Mitigate operationally: use a multisig/hardware key for the control owner and verify the registrar address after every `setRegistrar`.

---

## 3. ID model and capacity

`LibProquint` treats a `bytes4` ID as two `bytes2` halves and normalizes the smaller half first. The canonical ID is therefore:

```text
min(leftHalf, rightHalf) || max(leftHalf, rightHalf)
```

This gives a deterministic, collision-free canonical representation for the intended encoding. The raw 32-bit space contains 4,294,967,296 values, but normalization makes the canonical unordered-pair space approximately half that size:

```text
65536 * 65537 / 2 = 2,147,516,416 canonical IDs
```

Both endpoint IDs are reserved structurally at construction via max-expiry records — no runtime guard code anywhere:

- `0x00000000` (`NULL_ID`) is an **unowned tombstone**: `owner == 0`, `expiry == type(uint64).max`, no `Transfer` event, not counted in supply. It reads as blank/no-id and can never be registered, transferred, or assigned as primary.
- `0xffffffff` (`CONTROL_ID`) is the **admin NFT**: minted to the control owner with max expiry. It behaves like a normal NFT — transferring it transfers admin rights.

Because `bytes4(0)` is also the sentinel used by `_primary[address]` to mean “no primary,” allowing it as a real ID would make the state representation ambiguous. Reserve both endpoints explicitly:

```text
0x00000000  NULL_ID / blank / no-name sentinel
0xffffffff  CONTROL_ID / deployment control sentinel
```

Reservation is done structurally, not with repeated checks: the constructor mints both IDs as records with `expiry = type(uint64).max`. Registration paths then fail naturally because a max-expiry record can never pass the availability check (`expiry == 0 || now > expiry + grace + premium`). The Registrar must compute that comparison in `uint256` to avoid an overflow panic.

### ID invariants that should be permanent

1. Every external ID is normalized before storage and lookup.
2. Every token ID is exactly the normalized `bytes4` value represented as `uint32`.
3. Every canonical ID maps to one deterministic label and one deterministic node.
4. Reversed halves cannot create a second record.
5. `NULL_ID` (`0x00000000`) is a permanent unowned tombstone; mint kernels require `expiry == 0`, so it can never be registered.
6. `CONTROL_ID` (`0xffffffff`) can never be registered (max expiry); it is transferable and its holder is the admin.
7. Decoder input must be rejected if it is not a valid Proquint label.
8. A reused ID must not retain old owner, resolver, approval, inbox, or primary state.

### Decoder issue

`LibProquint.decode1` and `decode` use an assembly lookup table but do not validate that each character belongs to the valid consonant/vowel alphabet. `decode` checks the hyphen, but malformed letters can be interpreted through zero/default lookup bytes instead of reverting. For an immutable identifier primitive, malformed labels should fail explicitly.

Add validation for:

- consonant positions: `b d f g h j k l m n p r s t v z`;
- vowel positions: `a i o u`;
- separator position: `-`;
- exact 5-1-5 length.

Keep the assembly optimization only after the input validation is proven equivalent.

---

## 4. Exact current state machine

The README's “Primary” and “Inbox” states are correct as product states, but expiry adds time phases. The complete reachable model is:

```text
NONE
  ├─ register             -> PRIMARY_ACTIVE
  └─ registerInbox        -> INBOX_ACTIVE

PRIMARY_ACTIVE
  ├─ moveToInbox          -> INBOX_ACTIVE (same owner, -7 days)
  ├─ transferFrom         -> INBOX_ACTIVE (new owner, -7 days)
  ├─ claimInboxAsPrimary  -> PRIMARY_ACTIVE for inbox ID;
  │                          old primary becomes INBOX_ACTIVE (-7 days)
  ├─ renew                -> PRIMARY_ACTIVE (later expiry)
  ├─ time                 -> PRIMARY_EXPIRED
  └─ available reuse      -> NONE, then new registration

INBOX_ACTIVE
  ├─ claimInbox           -> PRIMARY_ACTIVE
  ├─ transferFrom         -> INBOX_ACTIVE (new owner, -7 days)
  ├─ rejectInbox          -> NONE + refund
  ├─ cleanInbox           -> NONE + cleaner/owner payout
  ├─ claimInboxAsPrimary  -> PRIMARY_ACTIVE for inbox ID;
  │                          old primary becomes INBOX_ACTIVE
  └─ time                 -> INBOX_EXPIRED

PRIMARY_EXPIRED
  ├─ renew during grace   -> PRIMARY_ACTIVE
  ├─ premium replacement  -> NONE, then PRIMARY_ACTIVE for new owner
  └─ post-premium reuse   -> NONE, then fresh registration

INBOX_EXPIRED
  ├─ clean after delay    -> NONE
  ├─ post-expiry cleanup  -> NONE through later reuse
  └─ no claim/reject after inbox deadline
```

### State consistency requirements

The current state is derived from multiple fields and mappings:

```text
owner != 0                         record exists
inboxExpiry != 0                   inbox state
_primary[owner] == id              primary state
_inboxCount[owner]                 count of pending inbox IDs
_totalInbox                       global pending count
_totalSupply                      records including CONTROL_ID
```

For an immutable system, every transition must preserve these invariants:

```text
1. A live ID has exactly one owner.
2. A primary ID is exactly the ID stored in _primary[owner].
3. An inbox ID has inboxExpiry != 0 and is included exactly once in inboxCount.
4. A primary ID has inboxExpiry == 0.
5. A user has at most one primary.
6. A cleared ID has no owner, resolver, approval, primary pointer, or inbox count contribution.
7. totalInbox equals the number of records with inboxExpiry != 0.
8. Every mint/burn/transfer emits the expected ERC-721 event exactly once.
9. Every penalty subtracts exactly `TRANSFER_PENALTY` from the absolute expiry or reverts; it must never create an unintended future timestamp.
10. Expiry phase checks are consistent across ownership, resolution, renewal, transfer, and cleanup.
```

The current `BadState()` fail-safe branches are useful, but they should be supplemented with invariant/fuzz tests rather than treated as the primary design mechanism.

---

## 5. Expiry penalty: arithmetic versus product semantics

Current pattern:

```solidity
require(nodeRecord.expiry > block.timestamp, Expired());

unchecked {
    nodeRecord.expiry -= TRANSFER_PENALTY;
}
```

This appears in:

- `Inbox721._transfer`
- `Inbox721._moveToInbox`
- `Inbox721.claimInboxAsPrimary`

The penalty is applied to an absolute timestamp. If:

```text
now < expiry < now + 7 days
```

then the result is normally a timestamp in the past, not a huge future timestamp. The ID becomes expired immediately after the transition. The recipient may receive an inbox record whose `inboxExpiry` is still in the future, but whose name expiry is already past; it cannot become a valid primary until the name is renewed or the record is cleaned/replaced according to the rules.

That may be intentional: the penalty can consume the remaining lifetime. It may also be undesirable because a transfer can create an immediately unusable inbox item. This is a product invariant that must be chosen explicitly.

### Recommended policy choices

**Policy A — allow immediate expiry:**

- Keep the operation valid.
- Document that the seven-day penalty can expire a name immediately.
- Ensure `claimInbox`, `rejectInbox`, `cleanInbox`, renewal, and premium replacement handle this state consistently.
- Add an event or view that makes the post-penalty expiry obvious.

**Policy B — preserve active state:**

Require enough remaining lifetime before applying the penalty:

```solidity
require(nodeRecord.expiry > block.timestamp + TRANSFER_PENALTY, Expired());
nodeRecord.expiry -= TRANSFER_PENALTY;
```

This is not required to prevent a normal production-chain underflow; it is required only if the product rule is “a penalized transfer must remain active.”

### Arithmetic recommendation

Use checked subtraction or an explicit bound rather than relying on `unchecked`, especially if the contract may ever run on a chain whose timestamp is below seven days:

```solidity
require(nodeRecord.expiry >= TRANSFER_PENALTY, BadState());
nodeRecord.expiry -= TRANSFER_PENALTY;
```

For the real protocol, the important tests are semantic boundary tests:

- exactly seven days remaining;
- one second less than seven days;
- one second more than seven days;
- primary-to-inbox;
- primary-to-recipient transfer;
- inbox-to-inbox transfer;
- inbox/primary swap;
- whether each resulting inbox can be rejected, cleaned, renewed, or replaced.

---

## 6. Anti-gaming and anti-abuse review

### What each mechanism really does

| Mechanism | Useful protection | Limitation |
|---|---|---|
| Normalization | Prevents reversed-half duplicates | Does not prevent address farming or hoarding |
| Commit-reveal | Hides the desired ID during the delay and reduces front-running | Does not prove a unique human; bots can commit at scale |
| 25-second minimum | Gives a reveal delay | Does not stop a faster bot from committing first |
| 25-minute maximum | Bounds stale commitments | Does not rate-limit an attacker |
| One primary/address | Enforces a clear account state | Unlimited addresses bypass it |
| Inbox cap | Bounds pending state per address | Unlimited addresses bypass it |
| Inbox expiry | Prevents permanent pending storage and forces a decision | Does not stop repeated paid spam |
| Transfer penalty | Makes movement costly and prevents free churn | Near-expiry movement can consume all remaining active time and create an expired inbox state |
| Twin multiplier | Charges more for symmetric IDs | Only targets a special subset of IDs |
| Premium period | Protects old owners and makes immediate reacquisition costly | Does not stop wealthy attackers or prove identity |
| No-batching flag | Stops repeated protected calls to one contract instance in one transaction | Not Sybil resistance; harms composability |
| Fixed fees | Makes spam economically costly and predictable | A wealthy actor can still buy many names |

### Correct terminology

Use:

- anti-front-running;
- economic anti-abuse;
- bounded pending state;
- transfer friction;
- scarcity/pricing policy.

Do not call the system “Sybil-proof” unless an external uniqueness mechanism is added. Strong Sybil resistance requires an identity or social assumption outside ordinary EVM addresses.

### Why the current design can still be intentionally valid

The absence of perfect Sybil resistance does not make the design wrong. If the goal is to make abuse expensive and prevent cheap state griefing, the current tools are appropriate:

- registration fees make mass acquisition non-free;
- commitment windows prevent same-block reveal sniping;
- inbox limits bound per-address pending state;
- expiry and cleanup prevent permanent storage occupation;
- one primary provides a deterministic account UX;
- premium compensation reduces instant name theft;
- transfer penalties discourage churn and automated cycling.

The design goal should be stated as **cost-bounded abuse resistance**, not unique-human resistance.

### Recommended optional anti-abuse additions

These can be added without changing the core ID state model:

1. **Commitment bond**
   - Require a small refundable bond on `commit`.
   - Return it on successful reveal.
   - Send or burn it after expiry, depending on the intended incentive.
   - This makes mass commitments expensive before registration payment.

2. **Commitment ownership/rate policy**
   - The current storage is `mapping(bytes32 commitment => uint256 committedAt)`: it is global by commitment hash, not keyed by address.
   - Distinct commitments coexist; they do not overwrite one another.
   - Reusing the exact same commitment is blocked until its maximum age has passed, but the protocol has no per-address commitment cooldown or active-commitment limit.
   - If the intended rule is one active commitment per address, add `mapping(address => bytes32)` or an address nonce. If multiple concurrent commitments are useful, do not add this restriction; use a bond or rate policy instead.
   - Any such policy is anti-spam, not Sybil proof.

3. **Registration policy hook**
   - A fixed policy address can reject registration based on stake, allowlist, or attestation.
   - If the core must be immutable, this policy address must also be immutable or permanently frozen at deployment.

4. **External uniqueness gate**
   - If unique humans are a hard requirement, require an attestation bound to:
     `chainid`, registry address, recipient, ID, nonce, and expiration.
   - This is a separate trust model and should be documented as such.

5. **Explicit spam economics**
   - Publish the expected cost of filling one address's inbox and of operating many addresses.
   - Make cleanup rewards smaller than the minimum cost of creating spam.

Do not add these blindly. Each extra rule increases the immutable attack surface and must be tested as a state transition.

---

## 7. Immutable architecture recommendations

The current split is reasonable for a hard protocol:

```text
Registry/Inbox721 — canonical ID state and state transitions
Registrar         — registration economics and commit-reveal
Resolver          — optional user records
TokenURI          — presentation only
LibProquint       — immutable ID primitive
```

The redesign should be **simplification inside this architecture**, not removal of the product rules.

### 7.1 Keep admin pointers replaceable; keep the core immutable

The core `Registry`/`Inbox721` contract is the immutable part: ID records, ownership rules, inbox state machine, expiry phases, and transfer penalties never change.

The admin pointers (`registrar`, `defaultResolver`, `tokenURIGenerator`) stay replaceable by the control owner. This is intentional:

- a registrar with a bug or bad pricing can be swapped without migrating names;
- a resolver or metadata generator can be improved without touching ownership state;
- no one-way lock means no permanent bricking from a bad initial configuration.

Requirements before launch:

- verify the deployed registrar/resolver/metadata addresses;
- keep the control owner on a multisig or hardware key;
- document that registrar replacement does not change existing records, only future business logic.

### 7.2 Keep the inbox, but make it an explicit state

For this product, retaining `PRIMARY` and `INBOX` is reasonable. The critical improvement is to make state transitions auditable:

```solidity
enum State {
    NONE,
    PRIMARY,
    INBOX
}
```

There are two valid implementation choices:

#### Choice A — explicit enum

Store a compact state field and assert:

```text
PRIMARY => inboxExpiry == 0 && primary[owner] == id
INBOX   => inboxExpiry != 0 && primary[owner] != id
```

This makes state visible, but duplicates facts already represented by `inboxExpiry` and `_primary`. A second state source can itself become inconsistent.

#### Choice B — derived state with one internal transition kernel — recommended

Keep the current packed record shape for gas and use the two reserved IDs to make zero safe as the “no primary” sentinel. Forbid direct field mutations outside a small set of internal functions:

```solidity
_enterPrimary(id, owner, expiry)
_enterInbox(id, owner, expiry, inboxUntil)
_leavePrimary(id, owner)
_leaveInbox(id, owner)
_applyTransferPenalty(id)
_clearRecord(id)
```

Expose a view-only derived phase:

```solidity
phase(id) -> NONE | PRIMARY | INBOX | GRACE | PREMIUM | AVAILABLE
```

Do not store both an enum and multiple independent timestamps unless there is a measured need. The simplest safe design has one source of truth for each fact:

- record owner/resolver/expiry/inbox deadline;
- `_primary[owner]` for the primary relationship;
- `_inboxCount[owner]` for the bounded pending relationship;
- derived phase for time.

Use Choice A only if the explicit enum materially improves tooling or formal verification and the duplicate-state invariant is tested after every transition.

### 7.3 Centralize registrar callbacks

The current Registry exposes several privileged callbacks:

- `registerPrimary`
- `registerInbox`
- `registerExpiredPrimary`
- `renewRecord`
- `burnRejectedInbox`
- `burnExpiredInbox`

This is workable but increases the authorized surface. Keep the separate Registrar contract if desired, but use a narrow interface and central internal transition functions. Every callback should have a clear precondition and postcondition.

At minimum:

```text
registerPrimary       only available ID, active recipient, no primary
registerInbox         only available ID, valid recipient, inbox below cap
registerExpiredPrimary only premium phase, clear old state atomically
renewRecord           only an existing record and valid renewal phase
burnRejectedInbox     only live inbox, receiver, before inbox expiry
burnExpiredInbox      only expired inbox and cleanup delay satisfied by Registrar
```

The registry should not trust the Registrar to perform phase checks that are necessary for state safety. The Registry should enforce its own safety preconditions too.

### 7.4 Separate protocol owner from the control token

The `CONTROL_ID` reservation is valid if it is intentionally part of the ID namespace. Otherwise it creates special cases in:

- supply accounting;
- token metadata;
- transfers and approvals;
- ID availability;
- ownership semantics.

For an immutable hard ID system, choose one explicitly:

- **Reserved control ID:** document it as permanently unavailable and exclude it from ordinary supply/metadata views; or
- **Normal protocol owner:** use a separate owner slot and reserve no fake name.

Do not leave this ambiguous in an immutable deployment.

### 7.5 Universal Resolver design

The Resolver is now a **truly universal storage resolver** adapted from the LZ77-Resolver design pattern, accepting any bytes32 namehash (ENS/.eth, Proquint, .wei, .gwei, etc.):

**Universal design:** The resolver works with **any namehash-based system**, not just Proquint. During Proquint registration, the system stores ENS-compatible namehashes via `LibProquint.namehash4(id)`, but the resolver itself is namehash-agnostic. It can store and resolve data for ENS/.eth names, Proquint IDs, .wei, .gwei, or any other system that uses standard ENS-style namehashing.

**Storage model:** Flat `node → key → bytes` — one slot per record, no version history. Records are overwritten in place by `write` and removed entirely by `deleteRecord`/`deleteBatch`.

**API:**
- Writes: `write(node, key, data)`, `writeBatch(node, keys[], datas[])`
- Reads: `readBatch(node, keys[])` (decompresses LibZip-prefixed values), direct `records(node, key)` accessor for raw data
- Deletes: `deleteRecord(node, key)`, `deleteBatch(node, keys[])`
- Delegation: `setDelegate(node, delegateResolver)` for cross-TLD resolution
- ENS compatibility: `resolve(bytes calldata, bytes calldata request)` for ENSIP-10, `multicall(bytes[])` for ENSIP-23, and `fallback` for any ENS getter-style call where key = `keccak256(getter calldata)`
- Authorization: `approve(node, operator, approved)` for per-node operator approvals, `isApproved(node, operator)` view for auth checks

**Delegation support:** The resolver can delegate reads to external fixed resolvers (e.g., .wei, .gwei TLDs with their own resolvers). When a delegate is set and no local record exists for a key, the resolver automatically delegates the read to the external resolver. This enables cross-TLD resolution without requiring data duplication.

**Authorization chain:**
1. Node owner via `registry.owner(node)`
2. Per-node operator approvals via `approval[owner][node][operator]`
3. Registry `isApprovedForAll(owner, operator)` for ERC-721 operator compatibility
4. EIP-173 contract owner fallback (if node owner is a contract with `owner()`)

**Lifecycle semantics:**
- Writes are blocked after expiry (via `registry.owner(node)` returning zero for expired names)
- Stored records remain readable after expiry unless explicitly deleted
- Records are not automatically cleared on name reuse or ownership transfer
- A new owner inherits all existing resolver data for the node (overwrites are possible via `write`)
- Delegate settings persist across ownership transfers (new owner can change them)

**Compression:** LibZip support with automatic decompression on reads. Stored values can be prefixed with:
- `bytes4(keccak256("cdDecompress(bytes)"))` for cd-compressed data
- `bytes4(keccak256("flzDecompress(bytes)"))` for flz-compressed data
- Unprefixed data is returned as-is

**Removed complexity:**
- No version counters or historical version reads (`getAtVersion` removed)
- No per-key managers (replaced by simpler per-node approvals)
- No wildcard key (per-node approvals are simpler and sufficient)
- No DNS wire-format namehash parsing (uses standard namehash format)
- No Proquint-specific assumptions (works with any namehash-based system)

This design enables the resolver to serve as a **unified storage layer** for multiple naming systems while maintaining simplicity, ENS interoperability, and gas efficiency. The flat storage model matches the LZ77-Resolver reference implementation, and the delegation feature allows integration with existing TLD-specific resolvers without data migration.

### 7.6 Commitment domain separation

The current commitment is:

```solidity
keccak256(abi.encodePacked(normalizedId, secret, recipient))
```

For an immutable contract, domain separation is cheap insurance:

```solidity
keccak256(abi.encode(
    COMMITMENT_DOMAIN,
    address(this),
    block.chainid,
    normalizedId,
    secret,
    recipient,
    userNonce
))
```

Use `abi.encode`, not packed encoding, for a stable typed format. Include a nonce if the same tuple may be reused. Emit enough information in events for off-chain recovery without revealing the secret.

The current `registerInbox` and `registerPremium` intentionally bind the commitment to `to`, not necessarily to `msg.sender`. This supports gifts and third-party payment, but it should be documented because anyone who learns the secret can submit the reveal for the recipient.

### 7.7 Scope `noBatching` to registration intent

The transient guard is not a Sybil defense. Its useful purpose is to stop a caller from combining multiple commit/reveal registration actions against the same Registrar instance in one transaction, which preserves a meaningful registration delay and reduces atomic sniping/composition around the commit path.

The intended scope should be:

```text
commit          guarded
register        guarded
registerInbox   guarded
registerPremium guarded
transfer        not guarded
renew           not guarded unless a separate product rule requires it
```

Transfers should remain batchable. Every transfer still pays the same time penalty, so batching does not remove the economic cost. The penalty is the protocol's “time is money” mechanism: each movement consumes rented lifetime from the ID, regardless of whether calls are bundled.

Removing the guard from transfers improves ERC-721, router, smart-wallet, and ERC-4337 composability. Removing it from renewal is also reasonable because renewal is a payment/expiry operation, not a secrecy-sensitive reveal; if renewal remains guarded, that should be an explicit anti-composition rule.

Test the registration guard against:

- direct repeated calls;
- multicall contracts;
- delegatecall/proxy paths;
- smart-wallet callers;
- multiple Registrar instances;
- cross-contract calls.

Do not rely on the guard for anti-hoarding or identity uniqueness.

---

## 8. API and semantic consistency fixes

### 8.1 Expiry semantics

Currently:

- `owner(bytes4)` and `owner(bytes32)` return zero after expiry;
- `resolver(bytes4)` and `resolver(bytes32)` can still return a resolver after expiry;
- `ownerOf(tokenId)` still returns the stored owner for expired-but-not-cleared records;
- `tokenURI` still renders expired-but-not-cleared tokens.

This is not necessarily a bug, but the semantics must be explicit. Recommended API:

```solidity
ownerOfId(bytes4 id)              // active owner only
storedOwnerOfId(bytes4 id)        // historical/storage owner, if needed
phase(bytes4 id)                  // ACTIVE, GRACE, PREMIUM, AVAILABLE
resolverOfId(bytes4 id)           // define whether expiry is enforced
record(bytes4 id)                 // raw record for indexers
```

Avoid overloaded names:

```solidity
ownerOfId(bytes4)
ownerOfNode(bytes32)
resolverOfId(bytes4)
resolverOfNode(bytes32)
setResolverForId(bytes4, address)
setResolverForNode(bytes32, address)
```

### 8.2 Renewal semantics

`Registrar.renew` is callable by anyone who pays; it renews the name without changing ownership. This is useful for gifts and keep-alive services, but the README currently implies the owner performs renewal. Document it as:

> Anyone may pay to renew an existing name during the permitted renewal phase; ownership does not change.

### 8.3 Quotes and phase views

An immutable protocol needs predictable client behavior. Add pure/view functions for:

```solidity
quoteRegistration(id, years)
quoteRenewal(id, years)
quotePremium(id, years)
phase(id)
available(id)
inGrace(id)
inPremium(id)
```

Define all boundary comparisons (`<`, `<=`, `>`, `>=`) in one place and test exact timestamps.

### 8.4 Revenue and payouts

The current Registrar has a withdraw function, but the immutable deployment should define:

- who receives protocol revenue;
- whether withdrawal is immediate or delayed;
- what happens if a payout recipient rejects ETH;
- whether cleaner rewards can ever exceed the registration payment;
- whether previous-owner premium compensation is guaranteed or best-effort.

Use explicit events for withdrawals and payout parameters. Avoid `forceSafeTransferETH` unless forced delivery is truly intended, because it can make accounting and recipient behavior harder to reason about.

---

## 9. Test gaps required before freezing the contract

The current tests are broad and cover the normal lifecycle, but the immutable deployment needs adversarial boundary and invariant tests.

### Critical boundary tests

1. Transfer with exactly seven days remaining.
2. Transfer with less than seven days remaining; must revert, never wrap.
3. `moveToInbox` with less than seven days remaining.
4. `claimInboxAsPrimary` when the old primary has less than seven days remaining.
5. Inbox-to-inbox transfer with penalty boundary.
6. Expiry exactly at `expiry`, `expiry + grace`, `expiry + grace + premium`.
7. Inbox claim exactly at `inboxExpiry` and one second after.
8. Cleanup exactly at `inboxExpiry + ANYONE_PERIOD` and one second after.
9. Premium replacement at both premium boundaries.
10. Renewal at the last permitted grace timestamp.

### ID primitive tests

1. Invalid consonant at every consonant position.
2. Invalid vowel at every vowel position.
3. Invalid separator and missing separator.
4. Uppercase input, punctuation, and non-ASCII bytes.
5. Reversed halves always normalize to the same ID/node.
6. `CONTROL_ID` cannot be registered or transferred.
7. Token IDs above `uint32` always revert.

### Universal Resolver tests

1. Write and read basic records via `write` and `records` accessor.
2. Write reverts for unauthorized callers (non-owner, non-approved).
3. Write reverts for expired names (via Registry owner returning zero).
4. Per-node operator approvals via `approve`/`isApproved` work correctly.
5. Approvals are scoped to owner and revoked on ownership transfer.
6. Delegate resolver setting via `setDelegate` with authorization.
7. Batch writes via `writeBatch` with length validation.
10. Batch reads via `readBatch` with LibZip decompression and delegation.
11. Single and batch deletes via `deleteRecord`/`deleteBatch`.
12. ENSIP-10 `resolve` compatibility for single getter calls.
13. ENSIP-23 `multicall` compatibility for batch getter calls.
14. Fallback handler for direct ENS getter-style calls.
15. LibZip `cdCompress`/`flzCompress` prefix detection and decompression.
16. Raw data passthrough for non-compressed payloads.
17. Registry `isApprovedForAll` integration for ERC-721 operators.
18. EIP-173 contract owner fallback for smart contract node owners.
19. Overwrite behavior (new data replaces old data at same key).
20. Authorization reverts for unauthorized batch operations.
21. Universal compatibility with any bytes32 namehash (not Proquint-specific).

### Stateful invariant testing

Use a handler/state-machine fuzz test over random sequences of:

```text
commit
register
registerInbox
registerPremium
renew
transfer
moveToInbox
claimInbox
claimInboxAsPrimary
rejectInbox
cleanInbox
warp
```

After every operation, assert:

```text
- expiry changes follow the selected penalty policy and never create an unintended future timestamp;
- no duplicate canonical IDs;
- primary pointers match records;
- inbox counts match records;
- totalInbox and totalSupply remain correct;
- cleared records have no stale approval/resolver/account pointers;
- owner/node lookups agree;
- unauthorized actors cannot mutate state.
```

Run fuzzing with timestamps deliberately placed near every boundary, not only with random broad timestamps.

---

## 10. Prioritized action list before immutable deployment

### P0 — must resolve before deployment

1. Reserve both `0x00000000` (unowned tombstone) and `0xffffffff` (transferable admin NFT) as constructor records with `expiry = type(uint64).max`. They are permanently unregisterable with no extra guard code — mint kernels require `expiry == 0` and premium/renewal fail naturally on max-expiry records. Zero stays safe as the `_primary` “none” sentinel. (Implemented.)
2. Decide the intended near-expiry penalty policy: allow immediate expiry (current) or require at least seven days remaining.
3. Keep the Registrar availability comparison in `uint256` so max-expiry reserved records revert with `NameNotAvailable` instead of an arithmetic panic. The original fix covered `register`/`registerInbox`; `renew` still added `GRACE_PERIOD` in `uint64` and panicked on reserved IDs. Fixed by rejecting `type(uint64).max` expiry before the addition. (Implemented.)
4. Validate all Proquint decoder characters and reject malformed labels. (Implemented.)
5. Define one authoritative expiry/phase model and apply it consistently.
6. Keep `CONTROL_ID` out of the inbox state machine. `_transfer` previously routed every token — including the admin NFT — into the recipient's inbox and applied the 7-day penalty, which set `inboxExpiry` and made the admin NFT burnable via `rejectInbox`/`cleanInbox`, permanently zeroing the control owner. `_transfer` now transfers `CONTROL_ID` directly, and `_burn` refuses it. (Implemented.)

### P1 — strongly recommended before deployment

1. Add invariant/state-machine fuzz tests with timestamp boundary control.
2. Bind commitments to chain ID, contract address, and an explicit domain.
3. Document third-party renewal and gift registration semantics.
4. Decide whether `ownerOf` and resolver reads expose expired records.
5. Add quote and phase view functions.

### P2 — simplify and improve integration

1. Replace overloaded owner/resolver methods with explicit names.
2. Centralize Registry transition logic and narrow the privileged Registrar interface.
3. Add withdrawal/payout events and define payout failure policy.
4. Reduce duplicated errors/interfaces and make the final ABI intentional.

---

## 11. Final recommended architecture

Do not remove the product's deliberate states. Freeze a smaller, explicit version of them:

```text
Immutable Registry / Inbox core
  - canonical bytes4 ID normalization
  - constructor-reserved NULL_ID and CONTROL_ID (max expiry)
  - explicit PRIMARY and INBOX transitions
  - expiry/grace/premium phase checks
  - replaceable registrar/resolver pointers, immutable core rules
  - ERC-721 compatibility only if required

Immutable Registrar
  - domain-separated commit/reveal
  - registration, renewal, premium replacement
  - fixed economics and payout rules
  - optional fixed anti-abuse policy

Optional Universal Resolver
  - flat `node → key → bytes` storage (no versioning)
  - works with any bytes32 namehash (ENS/.eth, Proquint, .wei, .gwei, etc.)
  - delegation support for cross-TLD resolution (external fixed resolvers)
  - per-node operator approvals via `approve`
  - ENSIP-10 `resolve` and ENSIP-23 `multicall` compatibility
  - LibZip compression support with automatic decompression
  - Registry `isApprovedForAll` and EIP-173 contract owner fallback
  - shared authorization path through `_checkAuth`

Pure utilities
  - validated LibProquint
  - metadata generator outside critical state logic
```

The key design principle is:

> Make every ID transition explicit, monotonic, and economically accountable; make every privileged address fixed before launch; and describe commit-reveal/inbox/fees as anti-abuse mechanisms rather than proof of unique humans.

This preserves the hard-ID vision while removing ambiguity and addressing the real configuration, parsing, resolver, and state-policy risks that matter most for an immutable deployment. The earlier claim of a normal-chain expiry-wrap exploit has been withdrawn; the remaining expiry issue is an explicit near-expiry product-policy decision.

---

## 12. Reserved ID space: null ID and control ID

The canonical namespace must reserve both endpoints:

```text
0x00000000  NULL_ID     blank / no-name / absent sentinel
0xffffffff  CONTROL_ID  deployment control sentinel
```

With both values reserved, the usable canonical namespace is:

```text
2,147,516,416 - 2 = 2,147,516,414 IDs
```

### Why `NULL_ID` must be explicit

The current implementation uses `bytes4(0)` as the default value of `_primary[address]`, meaning “this address has no primary.” If `0x00000000` were registerable, a real primary could be indistinguishable from the absence of a primary:

```solidity
_primary[user] == bytes4(0)
```

That would break or complicate:

- `_hasActivePrimary`;
- `_balanceOf`;
- `claimInbox`;
- `claimInboxAsPrimary`;
- primary replacement and cleanup;
- off-chain indexer assumptions.

Reserve both IDs in the constructor by creating their records directly:

```solidity
// Tombstone: unowned, max expiry — blank space, never registerable
_records[NULL_ID] = NodeRecord({owner: address(0), resolver: address(0), expiry: type(uint64).max, inboxExpiry: 0});
// Admin NFT: minted to control owner, transferable (admin follows the token)
_records[CONTROL_ID] = NodeRecord({owner: controlOwner_, resolver: address(0), expiry: type(uint64).max, inboxExpiry: 0});
```

Consequences:

- `register`/`registerInbox` revert with `NameNotAvailable` (max-expiry record is never available; comparison in `uint256` to avoid overflow);
- `registerPremium` reverts with `NameNotAvailable` (max-expiry record is never expired);
- `renew` reverts because a max expiry can never be extended;
- mint kernels require `expiry == 0`, so tombstones stay unclaimed even against a misbehaving registrar;
- `CONTROL_ID` transfers directly and admin rights follow its owner; it must never enter the inbox state machine and must never be burnable, or admin control can be permanently destroyed (see §21, finding 1);
- `_primary[owner] == bytes4(0)` remains an unambiguous “no primary” sentinel because zero can never be claimed;
- tests must prove both IDs revert on every registration path and cannot be burned.

---

## 13. Proquint as a two-layer namespace

The intended system is best understood as two related but different namespaces:

### Machine namespace

```text
0x + 8 hexadecimal characters
```

This is a canonical 32-bit machine identifier. It is compact, sortable, cheap to store, and suitable for contract calls, indexes, and event token IDs.

### Human namespace

```text
proquint(id) -> 11-character label
```

Example:

```text
0x00010002 -> babab-babac
```

The human label is a reversible rendering of the machine ID. It is not an independent identity and does not add cryptographic privacy.

### Address namespace

An EVM address is 20 bytes / 160 bits. A full human rendering can encode the address as ten `bytes2` Proquint quints:

```text
20-byte address = 10 x bytes2
              = 10 x 5-character quints
              = 50 letters plus separators
```

A proposed display format is:

```text
pa:<chain>:<quint>-<quint>-<quint>-<quint>-<quint>-<quint>-<quint>-<quint>-<quint>-<quint>
```

or, for a single DNS-compatible label:

```text
<10 quints joined by hyphens>
```

The machine form remains the authoritative `0x` address. The Proquint address form is only a human-readable encoding and should include:

- chain/network context;
- an explicit `pa`/address prefix so it cannot be confused with a claimed 4-byte name;
- a checksum or error-detection suffix if users will type it manually;
- a canonical lowercase representation.

A 160-bit address has the same information content regardless of encoding. The longer Proquint form is readable, not private.

### Recommended namespaces

Do not overload one string grammar for all objects. Use explicit typed forms:

```text
pq:<11-char-label>                 claimed 32-bit Proquint ID
pa:<chain>:<10-quint-address>      literal EVM address
st:<chain>:<scheme>:<meta-address> stealth meta-address
node:<32-byte-namehash>            machine resolver node
```

A resolver may expose all of these, but the parser and client libraries should know which object type they are handling.

---

## 14. Pseudo-anonymity model

A Proquint name can be a pseudonym, but it is not anonymous by itself.

### What is public

The following are normally public and linkable:

- the claimed ID;
- current owner address;
- ERC-721 `Transfer` events;
- registration and renewal transactions;
- resolver records;
- payment source and timing;
- repeated use of the same address;
- transfers into and out of the inbox.

An observer can associate a Proquint with an address whenever the address is used directly. A human-readable label makes an address easier to communicate; it does not hide the address.

### What stealth delivery can hide

A stealth transfer can hide the recipient's long-term identity from the public chain by delivering to a fresh one-time address. It does not automatically hide:

- the sender;
- the ID/token being transferred;
- the stealth recipient address;
- timing and value;
- later activity from the stealth address;
- links created by a public resolver record or funding path.

For an ERC-721, the standard `Transfer` event exposes `tokenId` and destination. A stealth transfer therefore provides **recipient unlinkability**, not a fully shielded transfer. Hiding the token ID would require a shielded wrapper/escrow design and is materially more complex.

### Correct product claim

Use:

> Proquint provides human-readable pseudonyms and optional stealth delivery for recipient privacy.

Do not use:

> Proquint makes users anonymous or proves one unique person per name.

---

## 15. Stealth-address standards and applicable lessons

### ERC-5564 — Stealth Addresses

[ERC-5564](https://eips.ethereum.org/EIPS/eip-5564) defines the core model:

- a stealth meta-address contains spending and viewing public keys;
- a sender generates a one-time stealth address using an ephemeral key and shared secret;
- the recipient scans announcements, checks a view tag, and derives the spending key;
- a scheme ID identifies the cryptographic scheme;
- an announcer singleton emits an `Announcement` event with the stealth address, ephemeral public key, scheme ID, caller, and metadata.

Use ERC-5564's separation of spending and viewing keys. Do not store private viewing or spending material on-chain. The event metadata should contain only what a scanner needs, such as the view tag and an encrypted application context.

### ERC-6538 — Stealth Meta-Address Registry

[ERC-6538](https://eips.ethereum.org/EIPS/eip-6538) standardizes storage of stealth meta-addresses and supports registration by:

- the registrant directly;
- a third party using EIP-712 signatures;
- a smart contract account using EIP-1271.

It also uses scheme IDs and nonces. This is a strong pattern for a Proquint integration, but a public mapping from `pq:id` to a stealth meta-address can create a link between the pseudonym and its receiving key.

Recommended options:

1. **Public receiving profile:** store the meta-address in the resolver. Easy to use, but linkable.
2. **Private delivery profile:** exchange the meta-address off-chain or through an encrypted application layer. Better privacy, less composability.
3. **Rotating meta-address:** publish a new viewing/spending pair periodically and version it in the resolver. Better operational privacy, more scanning complexity.
4. **Per-transfer meta-address:** use a fresh meta-address or recipient-specific derivation for each delivery. Stronger separation, worse UX.

The resolver should expose the distinction explicitly:

```text
stealthMetaAddress       public receiving profile
stealthScheme            ERC-5564 scheme ID
stealthVersion           key rotation/version
```

Do not call a public stealth meta-address “private.” It is a public capability for generating private recipient destinations.

### ERC-1271 — Contract signatures

[ERC-1271](https://eips.ethereum.org/EIPS/eip-1271) defines `isValidSignature(bytes32,bytes)` for smart contract accounts. Proquint should support ERC-1271 wherever a current owner or authorized controller signs:

- resolver manager approvals;
- signed stealth-transfer authorizations;
- registrar/meta-address updates;
- permit-like approvals.

Do not use `ecrecover` only. If `owner` is a smart account, call ERC-1271 and require the standard magic value `0x1626ba7e`.

### ERC-6492 — counterfactual smart accounts

[ERC-6492](https://eips.ethereum.org/EIPS/eip-6492) extends contract signature validation to contracts that have not been deployed yet. This matters if a stealth recipient is a counterfactual smart account derived with `CREATE2`.

If Proquint accepts signed actions from an undeployed stealth account, define whether the protocol supports ERC-6492 wrappers. Otherwise require the account to be deployed before it can claim or transfer an ID.

### ERC-4337 — account abstraction

[ERC-4337](https://eips.ethereum.org/EIPS/eip-4337) provides smart contract accounts, UserOperations, bundlers, factories, paymasters, and sponsored execution. It is useful for stealth recipients because the recipient may have a valid stealth address but no ETH for the first claim/transfer.

Use ERC-4337 as an execution layer, not as the privacy primitive:

- ERC-5564 derives the recipient destination;
- ERC-4337 deploys or operates the recipient account;
- a paymaster can sponsor the first claim;
- ERC-1271 validates the account's signatures;
- the Proquint registry still enforces the ID state transition.

Do not make the core registry dependent on one EntryPoint version. Accept ordinary calls from the stealth account and let wallets/relayers use ERC-4337 externally.

### ERC-4494 — NFT permits

[ERC-4494](https://eips.ethereum.org/EIPS/eip-4494) defines EIP-712 signed approvals for ERC-721. It is preferable to inventing a custom signed transfer format if the requirement is gasless approval. If Proquint adds signed transfers, bind the signature to:

```text
chainId
registry address
id/tokenId
from
stealth recipient
nonce
deadline
operation type
```

Support ERC-1271 for contract owners. Make nonce consumption atomic and invalidate a signature after transfer, burn, or expiry.

### ERC-721 compatibility constraint

[ERC-721](https://eips.ethereum.org/EIPS/eip-721) requires standard ownership/approval semantics and emits `Transfer` on ownership changes. The current inbox transfer behavior is intentionally non-standard:

- it applies a time penalty;
- it puts the recipient into an inbox;
- it may reject transfers because the inbox is full;
- it can create an immediately expired name near expiry.

This is acceptable only if documented as a specialized ERC-721. A marketplace-compatible adapter should not silently imply ordinary NFT behavior.

---

## 16. Proposed Proquint stealth-transfer design

### 16.1 Separate three concepts

Do not merge these into one “owner” field conceptually:

```text
Name controller      address currently authorized to operate the ID
Delivery destination  one-time stealth address receiving the ID
Human alias           pq label for the ID or an application profile
```

A stealth transfer changes the controller to a one-time address. The human alias remains the same public ID. The long-term recipient's identity is not stored in the registry.

### 16.2 Recommended flow: stealth gift into inbox

```text
1. Recipient publishes or privately shares an ERC-5564 meta-address.
2. Sender selects schemeId and generates:
   - stealthAddress
   - ephemeralPubKey
   - viewTag
3. Sender commits the ID/secret to the stealthAddress as recipient.
4. Sender calls registerInbox(input, stealthAddress), or transfers the existing ID
   to stealthAddress through the normal ERC-721 path.
5. Sender emits/uses ERC-5564 Announcement with ephemeralPubKey and metadata.
6. Recipient scans announcements and derives the stealth private key.
7. Recipient calls claimInbox from stealthAddress, optionally through ERC-4337.
8. The ID becomes the stealth controller's primary if the primary policy permits it.
```

The existing `registerInbox(input, to)` already supports the important primitive: the payer and recipient can differ. The commitment is bound to `to`, so a sponsor can pay for delivery to a stealth destination.

### 16.3 Recommended flow: existing ID stealth transfer

For an existing ID:

```solidity
function transferToStealth(
    bytes4 id,
    address stealthAddress,
    uint256 schemeId,
    bytes calldata ephemeralPubKey,
    bytes calldata metadata
) external;
```

This should be a convenience wrapper, not a new ownership model. Internally it should:

1. verify ordinary ERC-721 authorization;
2. normalize and validate the ID;
3. validate `stealthAddress != 0` and not a reserved address policy;
4. apply the selected transfer/inbox/expiry policy exactly once;
5. emit the normal ERC-721 `Transfer` event;
6. call the canonical ERC-5564 announcer, or emit an equivalent fixed event if the announcer address is immutable.

Do not include the recipient's viewing key or meta-address in the event. Do not add a public `id -> recipient identity` mapping.

### 16.4 Claim semantics

A stealth recipient should be able to claim using only the derived one-time key:

```text
stealth address calls claimInbox(id)
```

For a smart account:

```text
UserOperation(sender = stealth smart account,
              callData = claimInbox(id))
```

The registry must not require the original sender, the meta-address owner, or an externally linked identity. The caller must simply control the current delivery/controller address.

If the recipient wants to move the ID to a long-term address, that later transfer is intentionally linkable from the stealth address. The user should be warned that privacy ends when the stealth address consolidates into a known wallet.

### 16.5 Announcement privacy

ERC-5564 announcements are public. Metadata should be minimal:

```text
metadata[0] = viewTag
metadata[1..] = encrypted application context or empty
```

Never place these in public metadata unless linkability is intended:

- Proquint human alias;
- recipient's normal address;
- resolver name;
- invoice/order ID in plaintext;
- sender identity beyond what the underlying transfer already reveals.

For ERC-721, the token ID is still exposed by `Transfer`. Full ID confidentiality requires a separate shielded wrapper and is not achieved by a stealth destination alone.

---

## 17. Better transition design for every ID state

The current state machine should be rewritten as a transition matrix before code freeze. Each operation needs an explicit precondition, mutation, event, and postcondition.

| Transition | Preconditions | State mutation | Required postcondition |
|---|---|---|---|
| `NONE -> PRIMARY` | ID available; recipient nonzero; recipient has no primary; valid payment/reveal | create record; set `_primary` | owner active, inbox expiry zero |
| `NONE -> INBOX` | ID available; recipient nonzero; inbox below cap; valid payment/reveal | create record; increment inbox count/total | owner active, inbox expiry set |
| `PRIMARY -> INBOX` | caller owns primary; ID active; inbox below cap | clear primary; apply exactly one penalty; increment inbox count | same owner, pending inbox |
| `PRIMARY -> INBOX` transfer | authorized sender; destination nonzero; destination inbox below cap; ID active | clear source primary if applicable; apply penalty; move owner; clear token approval | destination owns pending ID |
| `INBOX -> PRIMARY` | current inbox owner; inbox not expired; no active primary; ID still eligible | clear inbox expiry/count; set primary | exactly one primary |
| `INBOX -> INBOX` transfer | authorized current owner; destination inbox below cap; ID active/policy-valid | decrement source count; apply penalty; increment destination count; move owner | total inbox unchanged |
| `INBOX + PRIMARY -> PRIMARY + INBOX` swap | caller owns inbox and active primary; both IDs valid | new ID becomes primary; old ID becomes inbox; apply penalty to old primary | primary pointers and counts remain balanced |
| `INBOX -> NONE` reject | receiver owns inbox; before inbox deadline | burn; calculate refund | no stale record or count |
| `INBOX -> NONE` clean | inbox deadline plus cleaner delay passed | burn; split refund/reward | no stale record or count |
| `ACTIVE -> ACTIVE` renew | record exists; permitted phase; payment | extend expiry | expiry never decreases |
| `EXPIRED -> PRIMARY` premium replacement | exact premium phase; valid payment; old state cleared atomically | burn old state; create new primary | old resolver/approval/state cannot leak |
| `EXPIRED -> NONE` reuse | post-premium availability | clear stale state before mint | fresh record only |

### Transition kernel

Implement each row through a small internal kernel rather than allowing business logic to mutate fields independently:

```solidity
_enterPrimary(id, owner, expiry)
_enterInbox(id, owner, expiry, inboxUntil)
_leavePrimary(id, owner)
_leaveInbox(id, owner)
_applyPenalty(id)
_clear(id)
```

The kernel should enforce:

- `NULL_ID` and `CONTROL_ID` rejection;
- owner nonzero;
- phase correctness;
- count bounds;
- no duplicate primary;
- no stale approval/resolver state on fresh registration;
- exact event behavior.

This is more important than saving a few gas units through scattered `unchecked` blocks.

---

## 18. ENS v2 design lessons for Proquint

ENSv2 is not a direct template because Proquint is a flat 32-bit namespace, but its architecture gives useful lessons. See [ENSv2 architecture](https://ens.domains/blog/post/ensv2-architecture).

### Lesson 1 — make ownership and resolution explicit

ENSv2 moves from one flat global registry toward registries connected hierarchically, with each name able to define its registry and resolver. Proquint does not need one registry per 32-bit ID, but it should still expose explicit separation:

```text
ID ownership record
ID resolver record
ID lifecycle phase
ID subnamespace/policy, if added later
```

Do not hide these meanings in overloaded methods and sentinel values.

### Lesson 2 — expiration should have a clear resolution result

ENSv2 emphasizes immediate expiration behavior and avoiding zombie records. Proquint may retain records internally for grace/premium/reuse accounting, but public resolution should explicitly choose one:

```text
active-only resolution       expired IDs return no operational records
historical resolution        separate API for raw historical state
```

Do not let `resolver()` remain discoverable after expiry accidentally while `owner()` returns zero.

### Lesson 3 — roles are better than broad operator authority

ENSv2 replaces much of the older fuse complexity with granular roles. Proquint's resolver managers should follow the same principle:

```text
owner role
record-specific role
key-specific role
wildcard role
expiry/revocation
```

A resolver manager must never become an owner of the name, and owner changes must invalidate or scope old manager permissions correctly.

### Lesson 4 — universal resolution hides client complexity

ENSv2 uses a Universal Resolver to hide registry traversal, resolver selection, and CCIP-Read behavior. Proquint can use a small fixed `resolve(bytes4 id, bytes calldata query)` or `resolve(bytes calldata name, bytes calldata data)` entry point, while retaining direct low-level views for contracts.

This helps wallets and Proquint clients without making the core ID registry hierarchical.

### Lesson 5 — do not overbuild hierarchy prematurely

The Proquint ID is already a fixed flat machine namespace. Creating a registry contract per ID would add deployment and trust complexity without improving the core use case. If subnames are eventually needed, add a separate explicit namespace policy under a claimed Proquint ID rather than changing the meaning of the 32-bit root ID.

---

## 19. Lean state-management and optimization plan

The core should not store every conceptual state as a separate variable. Store only facts that cannot be derived cheaply, then derive phase and capabilities from those facts.

### Keep

```text
_records[id]                 owner, resolver, expiry, inboxExpiry
_idsByNode[node]             reverse lookup for node-based resolver APIs
_tokenApprovals[id]          ERC-721 per-token approval
_operatorApprovals[owner]    ERC-721 operator approval
_primary[owner]              one primary relationship
_inboxCount[owner]           bounded pending count
_totalInbox                  public aggregate if clients need it
_totalSupply                 public ERC-721 aggregate if clients need it
```

### Avoid adding

```text
stored enum + inboxExpiry + primary mapping
stored expired/active booleans
stored phase timestamps that duplicate expiry
per-ID stealth ownership metadata
per-address identity claims in the core registry
```

A stored enum alongside `inboxExpiry` and `_primary` would create three representations of state. That is not simpler. Use the reserved zero ID to make the existing sentinel representation safe, centralize writes, and expose a derived `phase(id)` view.

### Transition kernel

All state mutation should go through these internal operations:

```solidity
_createPrimary(id, owner, expiry)
_createInbox(id, owner, expiry, inboxUntil)
_promoteInbox(id, owner)
_demotePrimary(id, owner)
_moveInbox(id, from, to)
_clearRecord(id)
_applyTransferPenalty(id)
```

Each operation should update every related mapping in one place. External methods should only perform authorization/payment/phase checks and call the kernel.

### Optimization priorities

1. Optimize away duplicated state before optimizing assembly.
2. Keep `bytes4` IDs and `uint64` timestamps; they are already appropriate.
3. Normalize exactly once at each external boundary, then pass canonical IDs internally.
4. Keep the reverse node mapping because a `bytes32` namehash cannot generally be inverted into a `bytes4` ID.
5. Remove `noBatching` from transfers and probably renewal; keep it for commit/reveal registration if the delay/composition threat is intentional.
6. Keep transfer penalties on every transfer, including batched transfers; batching must not change the result.
7. Put configuration in immutable constructor values or one-way locked storage.
8. Keep TokenURI/Blockies outside the critical state transition path if deployment size and upgrade authority are concerns.
9. Use custom errors and typed narrow interfaces rather than broad concrete-contract coupling.
10. Optimize only after invariant and boundary tests prove the state machine.

### Core views to add

```solidity
function phase(bytes4 id) external view returns (Phase);
function isActive(bytes4 id) external view returns (bool);
function primaryOf(address owner) external view returns (bytes4);
function inboxState(bytes4 id) external view returns (address owner, uint64 until, uint64 nameExpiry);
```

These views reduce client-side reconstruction and prevent applications from guessing state from sentinel fields.

## 20. Recommended final model

### Core identity model

```text
0x00000000        invalid/null
0xffffffff        reserved control
all other IDs     canonical Proquint names
```

### Human/machine model

```text
0x12345678        machine ID
pafaf-...        human rendering of that ID
0x20-byte addr    machine account/controller
10-quint address  human rendering of that address
```

### Privacy model

```text
public Proquint ID       pseudonymous public handle
normal owner address     public controller and linkability
stealth destination      one-time recipient controller
viewing key              private scanner capability
spending key             private controller capability
```

### Standard integration model

```text
ERC-5564   stealth address generation and announcements
ERC-6538   optional meta-address registry
ERC-1271   smart-account signature validation
ERC-6492   counterfactual smart-account signatures
ERC-4337   deployment, relaying, and sponsored claim execution
ERC-4494   optional signed ERC-721 approval
ERC-721    public ownership/event compatibility
ENSv2      explicit ownership/resolver/role/expiry design lessons
```

The immutable protocol should not invent a new cryptographic stealth scheme. Use ERC-5564 scheme IDs and a fixed announcer integration. Proquint should provide the namespace, state machine, and optional resolver records; established standards should provide key derivation, signatures, account abstraction, and announcements.

### Final principle

> Proquint should be a public, scarce, human-readable pseudonym for a machine ID, with optional ERC-5564 stealth delivery of control. The ID remains public and auditable; the recipient's long-term identity need not be public. State transitions must be explicit, bounded, and irreversible where intended, while privacy must come from one-time cryptographic destinations rather than from the Proquint encoding itself.

### Research references

- [ERC-5564: Stealth Addresses](https://eips.ethereum.org/EIPS/eip-5564)
- [ERC-6538: Stealth Meta-Address Registry](https://eips.ethereum.org/EIPS/eip-6538)
- [ERC-1271: Contract Signature Validation](https://eips.ethereum.org/EIPS/eip-1271)
- [ERC-6492: Signature Validation for Predeploy Contracts](https://eips.ethereum.org/EIPS/eip-6492)
- [ERC-4337: Account Abstraction](https://eips.ethereum.org/EIPS/eip-4337)
- [ERC-4494: Permit for ERC-721](https://eips.ethereum.org/EIPS/eip-4494)
- [ERC-721: Non-Fungible Token Standard](https://eips.ethereum.org/EIPS/eip-721)
- [ENSv2 architecture overview](https://ens.domains/blog/post/ensv2-architecture)

---

## 21. Edge-case findings and applied fixes

This section records code-level edge cases found while reviewing the current `src/` tree, with severity, trigger, and fix status. It is separate from the design recommendations above.

### Finding 1 (High, latent — fixed) — `CONTROL_ID` entered the inbox state machine

`Inbox721._transfer` applied inbox semantics to every token, including the admin NFT:

```solidity
uint8 count;
unchecked { count = ++_inboxCount[to]; }
nodeRecord.inboxExpiry = _computeInboxExpiry(count);
nodeRecord.owner = to;
```

Trigger:

1. `transferFrom(deployer, alice, CONTROL_ID)`.
2. `_transfer` sets `_records[CONTROL_ID].inboxExpiry` to a future timestamp, increments `_totalInbox` and `_inboxCount[alice]`, and applies the 7-day penalty (harmless on max expiry).
3. `Registrar.rejectInbox(CONTROL_ID)` passes every check in `burnRejectedInbox` (`owner == alice`, `inboxExpiry >= now`) and calls `_burn`, which zeroes `_records[CONTROL_ID]`. `cleanInbox` reaches the same `_burn` after `inboxExpiry + ANYONE_PERIOD`.
4. Once `_records[CONTROL_ID].owner == address(0)`, `_onlyControlOwner` can never be satisfied, so `setRegistrar`, `setDefaultResolver`, `setTokenURI`, and `transferOwnership` become permanently uncallable.

Practical exploitability is currently gated: both burn paths compute a refund from the record expiry, and for max-expiry `CONTROL_ID` the refund is on the order of `1e27` wei (hundreds of millions of ETH). `rejectInbox` and `cleanInbox` therefore revert on the payout transfer unless the Registrar holds an implausible balance, which rolls back the burn. The realistic harm today is state corruption — the admin NFT is treated as a pending inbox item, `_totalInbox` is inflated, and the token becomes reachable through `claimInbox`/`moveToInbox`/`claimInboxAsPrimary` — plus a latent permanent-admin-loss path if the payout math or economics ever change. Verified against the current code: with the Registrar funded, `rejectInbox(CONTROL_ID)` burns the token and all admin setters then revert.

Fix applied:

- `_transfer` special-cases `CONTROL_ID`: it updates owner/approval and emits `Transfer` without touching inbox counts, `inboxExpiry`, or the penalty.
- `_burn` rejects `CONTROL_ID` outright as defense in depth.

Regression tests: `test_transferFrom_controlToken_notInbox`, `test_controlToken_cannotBeBurned`.

Design note: the same class of bug applies to any future reserved/non-inbox ID. The transition kernel proposed in §17 should treat "reserved IDs never enter inbox/reject/clean paths" as an explicit invariant rather than an implicit consequence of the mint kernels.

### Finding 2 (Low, fixed) — `renew` panicked on reserved IDs

`Registrar.renew` computed `currentExpiry + GRACE_PERIOD` in `uint64`. For `NULL_ID`/`CONTROL_ID`, `currentExpiry == type(uint64).max`, so the addition overflowed and reverted with `Panic(0x11)` instead of a named error. `register`/`registerInbox` already avoided this with a `uint256` cast; `renew` did not, so the P0 claim that reserved records "revert with `NameNotAvailable`" was only half true.

Fix applied: reject `currentExpiry == type(uint64).max` with `NameNotAvailable` before the addition, and perform the grace comparison in `uint256`. Regression test: `test_reservedIds_cannotRenew`.

### Finding 3 (Medium, open) — resolver batch delegation uses a different request format than single delegation

`_delegateResolve` forwards the original getter calldata, matching the ENSIP-10 `resolve(name, data)` convention:

```solidity
try IResolver(delegate).resolve("", request) ...
```

`_delegateReadBatch`, used by `readBatch` when a delegate is set, instead sends an ABI-encoded tuple:

```solidity
try IResolver(delegate).resolve("", abi.encode(node, keys)) ...
```

A delegate implementing this contract's own convention (node at `request[4:36]`, key = `keccak256(request)`) or standard ENSIP-10 will not locate records for `abi.encode(node, keys)`. Single-node and batch delegation therefore cannot both work against the same delegate, and no test exercises a non-zero delegate that actually resolves.

Recommendation: define one delegation wire format. Either loop the single format per key, or document a custom `(node, keys)` batch interface and test it end to end. `_delegateMulticall` is also dead code.

### Finding 4 (Low, open) — malformed compressed values can revert reads

`_getLocal` treats any stored value whose first 4 bytes equal the `cdDecompress`/`flzDecompress` selector as compressed and calls `LibZip.*Decompress`. A node owner can store a 5+ byte value with that prefix but an invalid payload, making every read path (`readBatch`, `resolve`, `fallback`, `multicall`) revert for that key. Impact is self-inflicted for a single node, but one bad record reverts an entire cross-node `multicall`/`readBatch`. Consider returning the raw value on decompression failure, or documenting the prefix as a hard requirement.

### Finding 5 (Low, open) — no ERC-165 / ENSIP-10 `supportsInterface`

`UniversalResolver` does not implement `supportsInterface`, so the `fallback` answers `supportsInterface(bytes4)` with empty bytes. ENS tooling that probes `0x9061b923` (ENSIP-10) or `0x01ffc9a7` (ERC-165) may treat the resolver as unsupported. Add an explicit `supportsInterface` view.

### Boundary coverage still missing

The fixes above add three regression tests, but the boundary matrix in §9 remains open: near-expiry `transferFrom`/`moveToInbox`/`claimInboxAsPrimary` at exactly `expiry - 7 days`, inbox claim exactly at `inboxExpiry`, cleanup exactly at `inboxExpiry + ANYONE_PERIOD`, and the premium-phase edges. These should be locked before freezing the core.
