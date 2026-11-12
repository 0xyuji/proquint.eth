// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {LibProquint} from "./utils/LibProquint.sol";

/// @notice Minimal id-keyed core surface consumed by the node adapter.
interface IIdRegistry {
    function ownerOfId(bytes4 id) external view returns (address);
    function resolverOfId(bytes4 id) external view returns (address);
    function isApprovedForAll(address owner, address operator) external view returns (bool);
}

/// @title NodeIndex
/// @notice Optional namehash-format adapter. The core is bytes4-land and stores no node data.
///         `node` here is only the ENS-compatible `namehash` **wire format** used by ENS JS/wallet
///         layers — there is no ENS registry, resolver, or protocol interaction. This contract
///         caches `namehash4(id) -> id` so those layers can read ownership/resolvers by node.
/// @dev `index(id)` is permissionless and safe: the mapping `id -> node` is deterministic and the
///      entry is never invalidated (owner/expiry are read live from the core). Indexing a name you
///      do not own grants nothing.
contract NodeIndex {
    error ZeroAddress();

    IIdRegistry public immutable core;
    mapping(bytes32 node => uint32 id) public idOf;

    constructor(address core_) {
        require(core_ != address(0), ZeroAddress());
        core = IIdRegistry(core_);
    }

    /// @notice Cache the node for `id`. Idempotent; write-once per id.
    function index(bytes4 id) external {
        uint32 tokenId = uint32(LibProquint.normalize(id));
        idOf[LibProquint.namehash4(bytes4(tokenId))] = tokenId;
    }

    /// @notice Batch variant for indexers / registrars.
    function indexBatch(bytes4[] calldata ids) external {
        unchecked {
            for (uint256 i; i < ids.length; ++i) {
                uint32 tokenId = uint32(LibProquint.normalize(ids[i]));
                idOf[LibProquint.namehash4(bytes4(tokenId))] = tokenId;
            }
        }
    }

    /// @notice The namehash for an id (pure convenience; no storage).
    function getNode(bytes4 id) external pure returns (bytes32) {
        return LibProquint.namehash4(id);
    }

    function ownerOfNode(bytes32 node) external view returns (address) {
        uint32 tokenId = idOf[node];
        return tokenId == 0 ? address(0) : core.ownerOfId(bytes4(tokenId));
    }

    function resolverOfNode(bytes32 node) external view returns (address) {
        uint32 tokenId = idOf[node];
        return tokenId == 0 ? address(0) : core.resolverOfId(bytes4(tokenId));
    }

    function isApprovedForAll(address owner_, address operator) external view returns (bool) {
        return core.isApprovedForAll(owner_, operator);
    }
}
