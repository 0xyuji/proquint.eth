// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {Config} from "./Config.sol";

/// @notice ERC-721 safe-transfer callback (EIP-721).
interface IERC721Receiver {
    function onERC721Received(address operator, address from, uint256 tokenId, bytes calldata data)
        external
        returns (bytes4);
}

/**
 * @title ERC721
 * @notice Minimal ERC-721 / EIP-165 surface: ownership reads, approvals, and the
 *         transfer surface with the receiver-side `expiry` fee and the primary transfer lock.
 * @dev Abstract component on `Config` — reads and writes the shared state mappings directly.
 *      All core state is keyed by the canonical `bytes4` ID; the standard `uint256 tokenId`
 *      is only the boundary encoding `uint256(uint32(ID))`. Token IDs above `uint32` do not
 *      exist and never truncate into a real ID.
 */
abstract contract ERC721 is Config {
    /* ──────────────────────────────── EIP-165 ─────────────────────────────── */

    function supportsInterface(bytes4 interfaceId) public pure returns (bool) {
        return
            interfaceId == 0x01ffc9a7 // ERC-165
                || interfaceId == 0x80ac58cd // ERC-721
                || interfaceId == 0x5b5e139f; // ERC-721 Metadata
    }

    /// @dev Convert the standard uint256 tokenId to the canonical bytes4 ID.
    ///      Out-of-range IDs are rejected instead of truncating into a real ID.
    function _idOf(uint256 tokenId) internal pure returns (bytes4 ID) {
        require(tokenId <= type(uint32).max, NonexistentToken());
        ID = bytes4(uint32(tokenId));
    }

    /* ──────────────────────────── ERC-721 reads ───────────────────────────── */

    function balanceOf(address owner_) public view returns (uint256) {
        require(owner_ != address(0), InvalidOwner());
        return _account[owner_].balance;
    }

    function ownerOf(uint256 tokenId) public view returns (address) {
        address owner_ = _token[_idOf(tokenId)].owner;
        require(owner_ != address(0), NonexistentToken());
        return owner_;
    }

    function getApproved(uint256 tokenId) public view returns (address) {
        bytes4 ID = _idOf(tokenId);
        require(_token[ID].owner != address(0), NonexistentToken());
        return _approvals[ID];
    }

    function isApprovedForAll(address owner_, address operator) public view returns (bool) {
        return _operatorApprovals[owner_][operator];
    }

    function totalSupply() public view returns (uint256) {
        return _totalSupply;
    }

    /// @notice Raw expiry deadline for a token. Unknown/out-of-range IDs read `0`.
    function expiry(uint256 tokenId) public view returns (uint64) {
        if (tokenId > type(uint32).max) return 0;
        return _token[bytes4(uint32(tokenId))].expiry;
    }

    /// @notice Per-token resolver override (`0` follows the live `defaultResolver`).
    function resolver(uint256 tokenId) public view returns (address) {
        if (tokenId > type(uint32).max) return address(0);
        return _resolverOf[bytes4(uint32(tokenId))];
    }

    /* ────────────────────────── ERC-721 approvals ─────────────────────────── */

    function approve(address to, uint256 tokenId) public {
        bytes4 ID = _idOf(tokenId);
        address owner_ = _token[ID].owner;
        // An unminted token has `owner_ == 0`, which can never match `msg.sender` and can
        // never hold an operator approval — the single auth check rejects it too.
        require(msg.sender == owner_ || _operatorApprovals[owner_][msg.sender], NotOwnerNorApproved());
        require(to != owner_, ApprovalToCurrentOwner());
        _approvals[ID] = to;
        emit Approval(owner_, to, tokenId);
    }

    function setApprovalForAll(address operator, bool approved) public {
        require(operator != msg.sender, InvalidOperator());
        _operatorApprovals[msg.sender][operator] = approved;
        emit ApprovalForAll(msg.sender, operator, approved);
    }

    /* ────────────────────────────── Transfers ─────────────────────────────── */

    /**
     * @notice Move a live, non-primary token `from` -> `to`. A token that is its owner's primary
     *         is locked until cleared. The receiver pays a time fee off `expiry`: flat
     *         `DEFAULT_TRANSFER_FEE` below `FEE_FREE_COUNT` owned IDs, then one day per ID —
     *         bounded at 255 days by the `MAX_IDS` balance cap, which stays below `GRACE_PERIOD`.
     *         A fee that lands `expiry` in the past puts the name on the normal
     *         grace -> premium -> free path. Self-transfers revert rather than emit a no-op event.
     */
    function transferFrom(address from, address to, uint256 tokenId) public {
        bytes4 ID = _idOf(tokenId);
        Token memory tok = _token[ID];
        address owner_ = tok.owner;
        require(owner_ != address(0), NonexistentToken());
        require(from == owner_, TransferFromIncorrectOwner());
        require(to != address(0), TransferToZeroAddress());
        require(
            msg.sender == from || _operatorApprovals[from][msg.sender] || msg.sender == _approvals[ID],
            NotOwnerNorApproved()
        );
        require(from != to, TransferToSelf());
        Account memory fromAcct = _account[from];
        require(fromAcct.primary != ID, PrimaryLocked());
        uint64 exp = tok.expiry;
        require(exp > block.timestamp, Expired());

        uint256 count = _account[to].balance + 1;
        require(count <= MAX_IDS, TooManyIds());
        uint64 newExpiry = exp - (count < FEE_FREE_COUNT ? DEFAULT_TRANSFER_FEE : uint64(count * 1 days));
        delete _approvals[ID];
        unchecked {
            // forge-lint: disable-next-line(unsafe-typecast)
            _account[from].balance = fromAcct.balance - 1;
            // forge-lint: disable-next-line(unsafe-typecast)
            _account[to].balance = uint16(count);
        }
        _token[ID] = Token({owner: to, expiry: newExpiry});
        emit Transfer(from, to, tokenId);
    }

    function safeTransferFrom(address from, address to, uint256 tokenId) public {
        safeTransferFrom(from, to, tokenId, "");
    }

    function safeTransferFrom(address from, address to, uint256 tokenId, bytes memory data) public {
        transferFrom(from, to, tokenId);
        if (to.code.length != 0) {
            try IERC721Receiver(to).onERC721Received(msg.sender, from, tokenId, data) returns (bytes4 retval) {
                require(retval == IERC721Receiver.onERC721Received.selector, UnsafeRecipient());
            } catch {
                revert UnsafeRecipient();
            }
        }
    }
}
