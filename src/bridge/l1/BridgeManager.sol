// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {IBridgeAdapter} from "../common/IBridgeAdapter.sol";
import {IProquintOwner} from "../common/OPStackInterfaces.sol";
import {BridgeMessage} from "../common/BridgeMessage.sol";
import {LibProquint} from "../../utils/LibProquint.sol";

/**
 * @title BridgeManager
 * @notice Standalone L1 bridge manager. Routes an L1 name's ownership to a configured L2
 *         through a pluggable `IBridgeAdapter`, so new L2 types are added by deploying an
 *         adapter and calling `setChain`, not by editing the registry.
 *
 * @dev L1 is the source of truth. `bridge` does **not** transfer, lock, or mutate the L1
 *      record; it only emits an authenticated message. The L2 copy is a mirror used for
 *      on-chain resolution over that L2, and is always subordinate to L1 state.
 *
 *      Wire format (what L1 sends), via `BridgeMessage`:
 *        payload = abi.encode(uint8 op, bytes4 id, address to)
 *        op == 0 (OP_SET_OWNER): set the L2 owner of `id` to `to`.
 *      The payload is forwarded unchanged by the adapter; only the transport framing differs.
 *
 *      Authorization: the caller must be the L1 registry owner of the ID, or the manager owner.
 */
contract BridgeManager {
    error Unauthorized();
    error ZeroAddress();
    error UnknownChain(uint256 chainId);
    error ExtraOverflow();
    error NotAContract();

    event ChainSet(uint256 indexed chainId, address adapter, address target, uint256 extra);
    event ChainRemoved(uint256 indexed chainId);
    event Bridged(bytes4 indexed id, uint256 indexed chainId, address indexed to, address from);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    struct Chain {
        address adapter;
        uint96 extra; // OP Stack minGasLimit; packed with `adapter` in one slot
        address target;
    }

    /// @notice L1 registry implementing `ownerOfId(bytes4)`.
    address public immutable registry;
    address public owner;

    mapping(uint256 chainId => Chain chain) public chains;

    constructor(address registry_) {
        require(registry_ != address(0), ZeroAddress());
        require(registry_.code.length != 0, NotAContract());
        registry = registry_;
        owner = msg.sender;
    }

    modifier onlyOwner() {
        require(msg.sender == owner, Unauthorized());
        _;
    }

    /// @notice Add or update the adapter/target for an L2 chain.
    function setChain(uint256 chainId, address adapter, address target, uint256 extra) external onlyOwner {
        require(adapter != address(0) && target != address(0), ZeroAddress());
        require(adapter.code.length != 0, NotAContract());
        require(extra <= type(uint96).max, ExtraOverflow());
        chains[chainId] = Chain(adapter, uint96(extra), target);
        emit ChainSet(chainId, adapter, target, extra);
    }

    /// @notice Remove an L2 chain route.
    function removeChain(uint256 chainId) external onlyOwner {
        delete chains[chainId];
        emit ChainRemoved(chainId);
    }

    /// @notice Transfer ownership of the manager (does not affect the L1 registry).
    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), ZeroAddress());
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    /**
     * @notice Bridge ownership of `id` to `to` on `chainId`.
     * @dev Callable by the L1 owner of `id` or the manager owner. `msg.value` is forwarded to
     *      the adapter as the transport fee.
     */
    function bridge(bytes4 id, uint256 chainId, address to) external payable {
        require(to != address(0), ZeroAddress());
        Chain memory c = chains[chainId];
        require(c.adapter != address(0), UnknownChain(chainId));
        require(msg.sender == owner || msg.sender == IProquintOwner(registry).ownerOfId(id), Unauthorized());

        bytes4 canonicalId = LibProquint.normalize(id);
        IBridgeAdapter(c.adapter).send{value: msg.value}(
            chainId, c.target, c.extra, BridgeMessage.encodeSetOwner(canonicalId, to)
        );
        emit Bridged(canonicalId, chainId, to, msg.sender);
    }

    /// @notice Quote the native fee to bridge `id` to `to` on `chainId`. `to` is part of the
    ///         payload so a payload-sensitive adapter quotes the exact message `bridge` will send.
    function quoteBridge(bytes4 id, uint256 chainId, address to) external view returns (uint256) {
        require(to != address(0), ZeroAddress());
        Chain memory c = chains[chainId];
        require(c.adapter != address(0), UnknownChain(chainId));
        return IBridgeAdapter(c.adapter).quote(
            chainId, c.target, c.extra, BridgeMessage.encodeSetOwner(LibProquint.normalize(id), to)
        );
    }
}
