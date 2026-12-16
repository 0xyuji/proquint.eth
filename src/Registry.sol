// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {Config} from "./Config.sol";
import {LibProquint} from "./utils/LibProquint.sol";

/**
 * @title Registry
 * @notice Registry domain of the proquint contract: the primary (reverse-registrar) pointer,
 *         ERC-137 namehash-format helper (`getNode`; node state lives in the optional adapter), resolver pointers, and the `defaultResolver` admin.
 * @dev Abstract component on `Config` — reads and writes the shared state mappings directly.
 *      Registration/renewal business lives in `Registrar`; token transfers in `ERC721`.
 */
abstract contract Registry is Config {
    /* ───────────────────── Primary (reverse registrar) ────────────────────── */

    /// @notice Set one of your active tokens as your primary name. The primary is transfer-locked
    ///         until you switch it.
    function setPrimary(bytes4 id) external {
        bytes4 ID = LibProquint.normalize(id);
        Token memory tok = _token[ID];
        require(tok.owner == msg.sender, NotOwner());
        require(tok.expiry > block.timestamp, Expired());
        _account[msg.sender].primary = ID;
        emit PrimarySet(msg.sender, ID);
    }

    /// @notice Clear your primary name, unlocking it for transfer.
    function clearPrimary() external {
        _account[msg.sender].primary = 0;
        emit PrimarySet(msg.sender, bytes4(0));
    }

    function primaryOf(address owner_) external view returns (bytes4) {
        return _account[owner_].primary;
    }

    /* ────────────────────────────── Resolvers ─────────────────────────────── */

    function setDefaultResolver(address newResolver) external onlyOwner {
        require(newResolver != address(0), ZeroAddress());
        emit DefaultResolverUpdated(defaultResolver, newResolver);
        defaultResolver = newResolver;
    }

    /// @notice Point a name at a custom resolver. Only the owner of a live name may set it —
    ///         the same expiry gate as `ownerOfId`, so a stale owner can't repoint
    ///         resolution during grace/premium.
    function setResolverForId(bytes4 id, address newResolver) external {
        bytes4 ID = LibProquint.normalize(id);
        Token memory tok = _token[ID];
        require(tok.owner == msg.sender, Unauthorized());
        require(tok.expiry > block.timestamp, Expired());
        _resolverOf[ID] = newResolver;
    }

    /* ──────────────────────────────── Views ───────────────────────────────── */

    /// @notice Effective expiry: `0` once the name is available (never registered, burned, or at or
    ///         past `expiry + PREMIUM_END`). Active, grace, and premium names return their raw
    ///         deadline. `>=` matches `registerPremium`'s strict `<` upper bound so there is no
    ///         dead second where neither the premium nor the free path applies.
    function expiry(bytes4 id) external view returns (uint64) {
        bytes4 ID = LibProquint.normalize(id);
        uint64 exp = _token[ID].expiry;
        // `exp == 0` reads 0 anyway; `max` tombstones can never satisfy the bound.
        if (block.timestamp >= uint256(exp) + PREMIUM_END) return 0;
        return exp;
    }

    function resolverOfId(bytes4 id) external view returns (address) {
        bytes4 ID = LibProquint.normalize(id);
        if (_token[ID].owner == address(0)) return address(0);
        address r = _resolverOf[ID];
        return r == address(0) ? defaultResolver : r;
    }

    function ownerOfId(bytes4 id) external view returns (address) {
        bytes4 ID = LibProquint.normalize(id);
        Token memory tok = _token[ID];
        if (tok.expiry <= block.timestamp) return address(0);
        return tok.owner;
    }

    function recordExists(bytes4 id) external view returns (bool) {
        bytes4 ID = LibProquint.normalize(id);
        Token memory tok = _token[ID];
        return tok.expiry > block.timestamp && tok.owner != address(0);
    }

    /// @notice Lifecycle phase of a name.
    /// @dev `Reserved` is twin IDs (including the max-expiry `NULL_ID`/`CONTROL_ID` tombstones);
    ///      `Free` is any slot at or past `expiry + PREMIUM_END` (never registered, burned, or fully lapsed).
    enum Phase {
        Free,
        Active,
        Grace,
        Premium,
        Reserved,
        BurnWait
    }

    /// @notice Lifecycle phase of `id` at the current timestamp.
    /// @dev Mirrors the live gates exactly: grace is `[expiry, expiry + GRACE]`, premium is the
    ///      half-open `(expiry + GRACE, expiry + GRACE + PREMIUM)`, and free is at or past
    ///      `expiry + PREMIUM_END`.
    function phase(bytes4 id) external view returns (Phase) {
        bytes4 ID = LibProquint.normalize(id);
        // Twins (including the zero/max tombstone endpoints) are never registerable.
        if (LibProquint.isTwin(ID)) return Phase.Reserved;
        Token memory tok = _token[ID];
        uint256 exp = tok.expiry;
        if (exp == type(uint64).max) return Phase.Reserved;
        // A burned name stores `owner = 0` and an expiry back-dated by `GRACE - BURN_WAIT`;
        // that keeps the standard premium/free math while exposing the wait as its own phase.
        if (tok.owner == address(0)) {
            if (exp == 0) return Phase.Free;
            if (block.timestamp >= exp + PREMIUM_END) return Phase.Free;
            return block.timestamp <= exp + GRACE_PERIOD ? Phase.BurnWait : Phase.Premium;
        }
        if (block.timestamp >= exp + PREMIUM_END) return Phase.Free;
        if (block.timestamp > exp + GRACE_PERIOD) return Phase.Premium;
        if (block.timestamp >= exp) return Phase.Grace;
        return Phase.Active;
    }

    /// @notice Whether `id` can be registered right now — the same `expiry + PREMIUM_END` gate as
    ///         the `register*` paths, so tombstones read `false`.
    function available(bytes4 id) external view returns (bool) {
        bytes4 ID = LibProquint.normalize(id);
        if (LibProquint.isTwin(ID)) return false;
        uint64 exp = _token[ID].expiry;
        return exp == 0 || block.timestamp >= uint256(exp) + PREMIUM_END;
    }

    function getNode(bytes4 id) external pure returns (bytes32) {
        // `namehash4` encodes via the normalized halves, so an explicit normalize is redundant.
        return LibProquint.namehash4(id);
    }

}
