// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {IL2CrossDomainMessenger} from "../common/OPStackInterfaces.sol";
import {L2Registry} from "./L2Registry.sol";
import {BridgeMessage} from "../common/BridgeMessage.sol";
import {LibProquint} from "../../utils/LibProquint.sol";

/**
 * @title L2Bridge
 * @notice L2 receiver that authenticates L1 bridge messages and applies them to `L2Registry`.
 * @dev Two entry points cover the two transport families:
 *      - `onL1Message` for OP Stack: the source is read from the canonical L2 messenger via
 *        `xDomainMessageSender()`.
 *      - `onBridgeMessage` for generic messengers that pass the authenticated source explicitly.
 *      Both require `msg.sender == l2Messenger` and the reported source to equal `l1Sender`.
 *
 *      Handling (what L2 does with a message):
 *        1. Authenticate `msg.sender` and the reported L1 source.
 *        2. Decode `BridgeMessage`: `abi.encode(uint8 op, bytes4 id, address to)`.
 *        3. Apply to `L2Registry` (currently only `op == OP_SET_OWNER`).
 *      L1 ownership is unaffected; this only updates the L2 resolution mirror.
 */
contract L2Bridge {
    error Unauthorized();
    error ZeroAddress();
    error BadOp();
    error ChainIdOverflow();
    error NotAContract();

    event MessengerUpdated(address indexed previousMessenger, address indexed newMessenger);
    event L1SenderUpdated(address indexed previousSender, address indexed newSender);
    event L1ChainIdUpdated(uint256 indexed previousChainId, uint256 indexed newChainId);
    event RegistryUpdated(address indexed previousRegistry, address indexed newRegistry);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event MessageApplied(uint8 indexed op, bytes4 indexed id, address to);

    address public owner;
    address public l2Messenger;
    address public l1Sender;
    uint64 public l1ChainId; // packed with `l1Sender` in one slot
    L2Registry public registry;

    constructor(address owner_, address l2Messenger_, address l1Sender_, address registry_, uint256 l1ChainId_) {
        require(
            owner_ != address(0) && l2Messenger_ != address(0) && l1Sender_ != address(0) && registry_ != address(0),
            ZeroAddress()
        );
        require(l1ChainId_ <= type(uint64).max, ChainIdOverflow());
        require(l2Messenger_.code.length != 0 && registry_.code.length != 0, NotAContract());
        owner = owner_;
        l2Messenger = l2Messenger_;
        l1Sender = l1Sender_;
        registry = L2Registry(registry_);
        l1ChainId = uint64(l1ChainId_);
        emit OwnershipTransferred(address(0), owner_);
    }

    modifier onlyOwner() {
        require(msg.sender == owner, Unauthorized());
        _;
    }

    function setMessenger(address newMessenger) external onlyOwner {
        require(newMessenger != address(0), ZeroAddress());
        require(newMessenger.code.length != 0, NotAContract());
        emit MessengerUpdated(l2Messenger, newMessenger);
        l2Messenger = newMessenger;
    }

    function setL1Sender(address newSender) external onlyOwner {
        require(newSender != address(0), ZeroAddress());
        emit L1SenderUpdated(l1Sender, newSender);
        l1Sender = newSender;
    }

    function setL1ChainId(uint256 newChainId) external onlyOwner {
        require(newChainId <= type(uint64).max, ChainIdOverflow());
        emit L1ChainIdUpdated(l1ChainId, newChainId);
        l1ChainId = uint64(newChainId);
    }

    function setRegistry(address newRegistry) external onlyOwner {
        require(newRegistry != address(0), ZeroAddress());
        require(newRegistry.code.length != 0, NotAContract());
        address previous = address(registry);
        registry = L2Registry(newRegistry);
        emit RegistryUpdated(previous, newRegistry);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), ZeroAddress());
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    /// @notice OP Stack entry point. Authenticates via the canonical L2 messenger.
    function onL1Message(bytes calldata payload) external {
        require(msg.sender == l2Messenger, Unauthorized());
        require(IL2CrossDomainMessenger(l2Messenger).xDomainMessageSender() == l1Sender, Unauthorized());
        _apply(payload);
    }

    /// @notice Generic-messenger entry point. The trusted messenger supplies the authenticated source.
    function onBridgeMessage(uint256 srcChainId, address srcSender, bytes calldata payload) external {
        require(msg.sender == l2Messenger, Unauthorized());
        require(srcChainId == l1ChainId && srcSender == l1Sender, Unauthorized());
        _apply(payload);
    }

    function _apply(bytes calldata payload) internal {
        (uint8 op, bytes4 id, address to) = BridgeMessage.decode(payload);
        require(op == BridgeMessage.OP_SET_OWNER, BadOp());
        bytes4 canonicalId = LibProquint.normalize(id);
        registry.setOwner(canonicalId, to);
        emit MessageApplied(op, canonicalId, to);
    }
}
