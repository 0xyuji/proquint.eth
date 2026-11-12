// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {Config} from "./Config.sol";
import {LibProquint} from "./utils/LibProquint.sol";
import {IStakeVault} from "./stake/IStakeVault.sol";

/**
 * @title Registry
 * @notice Registry domain of the proquint contract: the primary (reverse-registrar) pointer,
 *         ENS-style namehash lookups, resolver pointers, and the `defaultResolver` admin.
 * @dev Abstract component on `Config` — reads and writes the shared state mappings directly.
 *      Registration/renewal business lives in `Registrar`; token transfers in `ERC721`.
 */
abstract contract Registry is Config {
    /* ───────────────────── Primary (reverse registrar) ────────────────────── */

    /// @notice Set one of your active tokens as your primary name. The primary is transfer-locked
    ///         until you switch it.
    function setPrimary(bytes4 id) external {
        bytes4 ID = LibProquint.normalize(id);
        uint256 tokenId = uint256(uint32(ID));
        require(_token[tokenId].owner == msg.sender, NotOwner());
        require(_token[tokenId].expiry > block.timestamp, Expired());
        // forge-lint: disable-next-line(unsafe-typecast)
        _account[msg.sender].primary = uint32(tokenId);
        emit PrimarySet(msg.sender, tokenId);
    }

    /// @notice Clear your primary name, unlocking it for transfer.
    function clearPrimary() external {
        _account[msg.sender].primary = 0;
        emit PrimarySet(msg.sender, 0);
    }

    function primaryOf(address owner_) external view returns (uint256) {
        return _account[owner_].primary;
    }

    /* ───────────────────────── Reserve acceptance ─────────────────────────── */

    /// @notice Opt in to reserve mints from someone else (`registerReserve` with `to == you`).
    ///         Off by default, so an address cannot be griefed by unsolicited mints filling its
    ///         `MAX_IDS` balance. You can always mint a reserve to yourself.
    function setAcceptsReserves(bool accepts) external {
        _account[msg.sender].accepts = accepts;
        emit ReserveAcceptanceSet(msg.sender, accepts);
    }

    function acceptsReserves(address account) external view returns (bool) {
        return _account[account].accepts;
    }

    /* ────────────────────────────── Resolvers ─────────────────────────────── */

    function setDefaultResolver(address newResolver) external onlyOwner {
        require(newResolver != address(0), ZeroAddress());
        emit DefaultResolverUpdated(defaultResolver, newResolver);
        defaultResolver = newResolver;
    }

    /// @notice Enable or disable the optional stake module (`address(0)` disables every hook).
    /// @dev A new vault must be bound to this deployment; the old vault must have no open
    ///      positions, so rotation can never strand stake that a later owner could claim.
    // `address(0)` is the intentional "disabled" sentinel.
    // forge-lint: disable-next-line(missing-zero-check)
    function setStakeVault(address newVault) external onlyOwner {
        address old = stakeVault;
        _requireVaultRotatable(old, newVault);
        emit StakeVaultSet(old, newVault);
        stakeVault = newVault;
    }

    /// @dev A rotation is only safe when the old vault has no open positions (nothing can be
    ///      stranded) and the new one is bound to this deployment (entitlement checks align).
    function _requireVaultRotatable(address old, address newVault) internal view {
        if (old != address(0)) require(IStakeVault(old).totalSharesHeld() == 0, StakeOutstanding());
        if (newVault != address(0)) require(IStakeVault(newVault).proquint() == address(this), InvalidStakeVault());
    }

    /// @notice Point a name at a custom resolver. Only the owner of a live name may set it —
    ///         the same expiry gate as `ownerOfId`/`ownerOfNode`, so a stale owner can't repoint
    ///         resolution during grace/premium.
    function setResolverForId(bytes4 id, address newResolver) external {
        _setResolver(uint256(uint32(LibProquint.normalize(id))), newResolver);
    }

    function setResolverForNode(bytes32 node, address newResolver) external {
        _setResolver(_idsByNode[node], newResolver);
    }

    /* ──────────────────────────────── Views ───────────────────────────────── */

    /// @notice Effective expiry: `0` once the name is available (never registered, burned, or at or
    ///         past `expiry + PREMIUM_END`). Active, grace, and premium names return their raw
    ///         deadline. `>=` matches `registerPremium`'s strict `<` upper bound so there is no
    ///         dead second where neither the premium nor the free path applies.
    function expiry(bytes4 id) external view returns (uint64) {
        uint64 exp = _rawExpiry(_tokenIdOf(id));
        // `exp == 0` reads 0 anyway; `max` tombstones can never satisfy the bound.
        if (block.timestamp >= uint256(exp) + PREMIUM_END) return 0;
        return exp;
    }

    function resolverOfId(bytes4 id) external view returns (address) {
        return _resolve(uint256(uint32(LibProquint.normalize(id))));
    }

    function resolverOfNode(bytes32 node) external view returns (address) {
        return _resolve(_idsByNode[node]);
    }

    function ownerOfId(bytes4 id) external view returns (address) {
        return _ownerOfLive(uint256(uint32(LibProquint.normalize(id))));
    }

    function ownerOfNode(bytes32 node) external view returns (address) {
        return _ownerOfLive(_idsByNode[node]);
    }

    function recordExists(bytes4 id) external view returns (bool) {
        return _ownerOfLive(uint256(uint32(LibProquint.normalize(id)))) != address(0);
    }

    /// @notice Lifecycle phase of a name.
    /// @dev `Reserved` is the max-expiry `NULL_ID`/`CONTROL_ID` tombstones; `Free` is any slot at or
    ///      past `expiry + PREMIUM_END` (never registered, burned, or fully lapsed).
    enum Phase {
        Free,
        Active,
        Grace,
        Premium,
        Reserved
    }

    /// @notice Lifecycle phase of `id` at the current timestamp.
    /// @dev Mirrors the live gates exactly: grace is `[expiry, expiry + GRACE]`, premium is the
    ///      half-open `(expiry + GRACE, expiry + GRACE + PREMIUM)`, and free is at or past
    ///      `expiry + PREMIUM_END`.
    function phase(bytes4 id) external view returns (Phase) {
        return _phaseOf(_rawExpiry(_tokenIdOf(id)));
    }

    /// @notice Whether `id` can be registered right now — the same `expiry + PREMIUM_END` gate as
    ///         the `register*` paths, so tombstones read `false`.
    function available(bytes4 id) external view returns (bool) {
        // Direct gate (not `_phaseOf == Free`): this view is hot and the single comparison is
        // ~240 gas cheaper than walking the full phase ladder.
        return block.timestamp >= uint256(_rawExpiry(_tokenIdOf(id))) + PREMIUM_END;
    }

    function getNode(bytes4 id) external pure returns (bytes32) {
        // `namehash4` encodes via the normalized halves, so an explicit normalize is redundant.
        return LibProquint.namehash4(id);
    }

    /* ───────────────────────────── Internal ───────────────────────────────── */

    /// @dev Normalized `bytes4` id → token id.
    function _tokenIdOf(bytes4 id) internal pure returns (uint256) {
        return uint256(uint32(LibProquint.normalize(id)));
    }

    /// @dev The stored (raw) deadline at `tokenId`, without lifecycle conversion.
    function _rawExpiry(uint256 tokenId) internal view returns (uint64) {
        return _token[tokenId].expiry;
    }

    /// @dev Phase for a raw deadline; the single source of truth for `phase`/`available`.
    function _phaseOf(uint256 exp) internal view returns (Phase) {
        if (exp == type(uint64).max) return Phase.Reserved;
        if (block.timestamp >= exp + PREMIUM_END) return Phase.Free;
        if (block.timestamp > exp + GRACE_PERIOD) return Phase.Premium;
        if (block.timestamp >= exp) return Phase.Grace;
        return Phase.Active;
    }

    /// @dev The name's owner while the record is live; `0` once `expiry <= now` (grace onward).
    ///      Same `expiry > now` convention as `transferFrom`/`setPrimary`/`rejectReserve`.
    function _ownerOfLive(uint256 tokenId) internal view returns (address) {
        if (_token[tokenId].expiry <= block.timestamp) return address(0);
        return _token[tokenId].owner;
    }

    /// @dev The name's stored resolver (pinned to `defaultResolver` at registration); `0` for
    ///      unminted names.
    function _resolve(uint256 tokenId) internal view returns (address) {
        if (_token[tokenId].owner == address(0)) return address(0);
        address resolver_ = _resolverOf[tokenId];
        // `0` means "use the current default" — registration does not write the default pointer.
        return resolver_ == address(0) ? defaultResolver : resolver_;
    }

    function _setResolver(uint256 tokenId, address newResolver) internal {
        require(_token[tokenId].owner == msg.sender, Unauthorized());
        require(_token[tokenId].expiry > block.timestamp, Expired());
        _resolverOf[tokenId] = newResolver;
    }
}
