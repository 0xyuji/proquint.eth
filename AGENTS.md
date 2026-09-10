# Proquint Name System — Agent Notes

## Commands

- Build: `forge build`
- Test: `forge test` (all suites must pass; 188 tests)
- Gas: `forge test --gas-report`
- Deploy (local): `./script/anvil.sh` (anvil + `forge script script/Deploy.s.sol`)

## Layout

- `src/` — flat contract layout; only `src/utils/` (LibProquint, TokenURI, Blockies) is a subdirectory.
- `test/` — `Proquint.t.sol` (integration: Registry+Registrar+UniversalResolver), `Registrar.t.sol` (pricing internals via harnesses), `Resolver.t.sol` (universal storage, delegation, per-node approvals, ENS compatibility, LibZip), `LibProquint.t.sol`, `CrossProquint.t.sol` (assembly vs reference impl), `TokenURI.t.sol` (writes SVGs to `test/svg`, gitignored).

## Gotchas

- **via_ir + `block.timestamp` in loops**: the optimizer hoists `TIMESTAMP` reads out of loops, so `vm.warp(block.timestamp + X)` freezes at the first iteration's target. Track time in a local accumulator and `vm.warp(t)` instead.
- Overloaded `owner(bytes4|bytes32)`, `resolver(bytes4|bytes32)`, `setResolver(bytes4|bytes32,...)` on `Registry` need staticcall/interface disambiguation in Solidity callers (see test helpers).
- Errors declared in `Inbox721` must be referenced as `Inbox721.ErrorName.selector` (not via `Registry.`).
- Reserved IDs are structural, no guard code: `NULL_ID` (`0x00000000`) is an unowned tombstone record (owner 0, max expiry, no Transfer event, not in supply); `CONTROL_ID` (`0xffffffff`) is a normal admin NFT (totalSupply starts at 1) — transferring it transfers admin rights. Mint kernels require `expiry == 0`.
- `noBatching` (tstore guard) exists only in the Registrar on commit/register paths; transfers and renewals are batchable. The commit-reveal delay already prevents mint+transfer in one tx.
- `claimInboxAsPrimary(bytes4 inboxId)` takes one arg; the old primary comes from `_primary[msg.sender]`.
- `forge-lint` is used: keep `// forge-lint: disable-next-line(...)` annotations when editing assembly blocks.
