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
 * @notice Minimal, non-assembly ERC-721 per EIP-721 / EIP-165: ownership reads, approvals, and the
 *         transfer surface with the receiver-side `expiry` fee and the primary transfer lock.
 * @dev Abstract component on `Config` — reads and writes the shared state mappings directly.
 */
abstract contract ERC721 is Config {
    /* ──────────────────────────────── EIP-165 ─────────────────────────────── */

    function supportsInterface(bytes4 interfaceId) public pure returns (bool) {
        return
            interfaceId == 0x01ffc9a7 // ERC-165
                || interfaceId == 0x80ac58cd // ERC-721
                || interfaceId == 0x5b5e139f; // ERC-721 Metadata
    }

    /* ──────────────────────────── ERC-721 reads ───────────────────────────── */

    function balanceOf(address owner_) public view returns (uint256) {
        require(owner_ != address(0), InvalidOwner());
        return _account[owner_].balance;
    }

    function ownerOf(uint256 tokenId) public view returns (address) {
        address owner_ = _token[tokenId].owner;
        require(owner_ != address(0), NonexistentToken());
        return owner_;
    }

    function getApproved(uint256 tokenId) public view returns (address) {
        require(_token[tokenId].owner != address(0), NonexistentToken());
        return _approvals[tokenId];
    }

    function isApprovedForAll(address owner_, address operator) public view returns (bool) {
        return _operatorApprovals[owner_][operator];
    }

    function totalSupply() public view returns (uint256) {
        return _totalSupply;
    }

    /// @notice Raw expiry deadline for a token.
    function expiry(uint256 tokenId) public view returns (uint64) {
        return _token[tokenId].expiry;
    }

    /// @notice Per-token resolver (pinned to `defaultResolver` at registration).
    function resolver(uint256 tokenId) public view returns (address) {
        return _resolverOf[tokenId];
    }

    /* ────────────────────────── ERC-721 approvals ─────────────────────────── */

    function approve(address to, uint256 tokenId) public {
        address owner_ = _token[tokenId].owner;
        // An unminted token has `owner_ == 0`, which can never match `msg.sender` and can
        // never hold an operator approval — the single auth check rejects it too.
        require(msg.sender == owner_ || _operatorApprovals[owner_][msg.sender], NotOwnerNorApproved());
        _approvals[tokenId] = to;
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
     *         grace -> premium -> free path.
     */
    function transferFrom(address from, address to, uint256 tokenId) public {
        address owner_ = _token[tokenId].owner;
        require(owner_ != address(0), NonexistentToken());
        require(from == owner_, TransferFromIncorrectOwner());
        require(to != address(0), TransferToZeroAddress());
        require(
            msg.sender == from || _operatorApprovals[from][msg.sender] || msg.sender == _approvals[tokenId],
            NotOwnerNorApproved()
        );
        require(_account[from].primary != tokenId, PrimaryLocked());
        uint64 exp = _token[tokenId].expiry;
        require(exp > block.timestamp, Expired());

        // A self-transfer moves nothing — no fee, no balance churn.
        if (from == to) {
            delete _approvals[tokenId];
            emit Transfer(from, to, tokenId);
            return;
        }

        uint256 count = _account[to].balance + 1;
        require(count <= MAX_IDS, TooManyIds());
        _token[tokenId].expiry = exp - _transferFee(count);

        delete _approvals[tokenId];
        unchecked {
            --_account[from].balance;
            // forge-lint: disable-next-line(unsafe-typecast)
            _account[to].balance = uint16(count);
        }
        _token[tokenId].owner = to;
        emit Transfer(from, to, tokenId);
    }

    /// @dev Receiver-side time fee: flat below `FEE_FREE_COUNT`, then one day per owned ID.
    function _transferFee(uint256 count) internal pure returns (uint64) {
        // forge-lint: disable-next-line(unsafe-typecast)
        return count < FEE_FREE_COUNT ? DEFAULT_TRANSFER_FEE : uint64(count * 1 days);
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
