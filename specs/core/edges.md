# Core edge review and cleanup plan

**Status: research alpha, not an audit or deployment approval.** This catalog distinguishes
reachable behavior from product decisions and unverified risks. The active boundary is
[`../scope.md`](../scope.md); deferred sidecars and bridges are not required core components.
Tests prove the checked scenarios, not the absence of other defects.

## Confirmed behavior and decisions

| Surface | Edge / condition | Current treatment |
| --- | --- | --- |
| `Config` | `NULL_ID`/`CONTROL_ID` have max expiry; owner controls resolver default, metadata generator, fee withdrawal and ownership handoff. | Tombstones are unmintable. Admin is immediate single-owner; timelock/renounce is a pre-freeze decision, not a claim of current protection. |
| `Registry` | Live means `expiry > now`; raw owner and resolver pointers remain readable through grace/free until burn or reclaim. A dead primary pointer can self-clear on registration. | Do not treat a historical ERC-721 owner or stored resolver pointer as active authorization. `setResolverForId` requires live ownership. |
| `Registrar` | Independent aged commitments may compete; revealing another person's commitment mints to its bound recipient. Grace renewal extends *old* expiry and anyone can pay. Raw-seconds cap and whole-year price cliffs matter. | `commit`/all `register*` remain `noBatching` per deployment/transaction; `renew` is permissionless and batchable. See [`../economics/attendance.md`](../economics/attendance.md). |
| `Registrar` | `cleanReserve` rejects a fully-free **primary**. A holder who never clears that pointer may leave one stale balance slot until reclaim. | Known limit of permissionless cleanup; a core policy change would need a separate decision (see below). |
| `ERC721` | Authorized self-transfers now revert `TransferToSelf`; even `safeTransferFrom` cannot use a no-op transfer to clear an approval or trigger a receiver callback. | Intentional non-standard ERC-721 restriction; callers should use `approve(tokenId, 0)` to clear an approval. Tests cover owner, approved operator, primary and safe transfer. |
| `ERC721` | Fee subtracts from the **raw timestamp**, not from time remaining: a late transfer can enter grace, but cannot instantly become free on current-timestamp chains (255d fee < 300d grace). | Typed `Token` assignments retain a packed storage slot, at a measured gas cost versus manual `sstore`; see [`../gas/2026-11-23.md`](../gas/2026-11-23.md). |
| `Proquint` / payment paths | `tokenURI` calls an owner-replaceable generator; safe transfers call receivers, and payment paths may refund ETH. | External calls can fail or reenter other public methods. `Committed`, `Renewed`, and `FeesWithdrawn` now emit before ETH callbacks to preserve log order; refund-callback burn tests pin commit/renew ordering. There is no privileged add-on callback. |
| `LibProquint` / metadata | Current low-bit-first encoding differs from the format-only original-proquint proposal. | Do not switch encoding or claim proposal conformance without resolving [`../../docs/format-compat.md`](../../docs/format-compat.md); namehash, labels and artwork would change. |
| `NodeIndex` / `UniversalResolver` | An unindexed ID has no node lookup; resolver records persist across owners, and old owner-address approvals/delegates can reactivate if that address reacquires the name. `resolve(name, request)` routes by the request node without validating the DNS name. | External integration risks, not core storage bugs. Transfer/reacquisition tests now demonstrate the stale record/permission behavior; policy still needs a decision. See [`../compat/namehash.md`](../compat/namehash.md) and [`../compat/resolver.md`](../compat/resolver.md). |
| Deferred bridge / stake | Bridge mirror can be stale or overwritten by an older message; prepaid stake credit is finite. | Research artifacts only; neither changes core lifecycle rules. See [`../deferred/`](../deferred/bridge.md). |

## Next actions, by priority

1. **P0 — verify the changed transfer policy:** keep owner/operator/safe self-transfer regression
   tests, fuzz preservation of owner, approval, balances and expiry on rejection, and check
   client/marketplace expectations of EIP-721 self-transfers before any freeze. Do not silently
   characterize this as a standard ERC-721 requirement.
2. **P1 — reconcile `cleanReserve` and primary slot accounting:** test a fully-free primary held
   by an inaccessible address at `MAX_IDS`; quantify whether the single stranded slot matters.
   Decide whether permissionless clearing is worth changing the primary lock or whether the
   present rule is intentional. Do not bypass premium/grace gates.
3. **P1 — resolver integration:** test stale record reads on transfer/reclaim and reactivation of
   owner-address approvals/delegation on reacquisition. Decide owner/epoch semantics externally;
   do not attach unbounded resolver cleanup to core registration.
4. **P1 — callbacks and competing commitments:** fuzz `register*`/`renew` refund reentry and
   receiver callbacks, and model independent aged commitments, not just copied reveals.
5. **P2 — optimization:** typed writes are chosen for readability/layout safety despite a
   +343 fresh-register / +335 non-self transfer-max gas cost in the controlled Solc comparison.
   Investigate alternatives only with same-profile A/B, runtime size and semantic tests; do not
   reintroduce hand-packed slots without an explicit maintainability tradeoff.
6. **P2 — product decisions:** settle format bit order, price sensitivity/address splitting,
   admin posture, and node-indexing operations. A full external security review and these open
   research gates precede any deployment claim.
