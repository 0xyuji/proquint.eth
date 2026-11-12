// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {IERC721Receiver} from "src/ERC721.sol";
import {Config} from "src/Config.sol";
import {Proquint} from "src/Proquint.sol";
import {Registry} from "src/Registry.sol";
import {Registrar} from "src/Registrar.sol";
import {UniversalResolver} from "src/Resolver.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {TokenURI} from "src/utils/TokenURI.sol";
import {NodeIndex} from "src/NodeIndex.sol";

/// @dev ERC721 receiver that accepts tokens.
contract ERC721Acceptor is IERC721Receiver {
    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }
}

/// @dev ERC721 receiver that rejects tokens.
contract ERC721Rejector {
    // No onERC721Received — will revert
}

contract BatchTransferCaller {
    function transferTwo(Proquint registry, address from, address to, uint256 first, uint256 second) external {
        registry.transferFrom(from, to, first);
        registry.transferFrom(from, to, second);
    }
}

/// @dev Bundles registrar calls into one transaction to exercise the noBatching tstore guard.
contract BatchRegistrarCaller {
    function commitTwo(Registrar registrar_, bytes32 first, bytes32 second) external payable {
        registrar_.commit{value: msg.value / 2}(first);
        registrar_.commit{value: msg.value - msg.value / 2}(second);
    }

    function commitAndRegister(Registrar registrar_, bytes32 commitment, bytes32 input, uint256 price)
        external
        payable
    {
        registrar_.commit{value: msg.value - price}(commitment);
        registrar_.register{value: price}(input);
    }

    function registerReserveTwo(
        Registrar registrar_,
        bytes32 first,
        bytes32 second,
        uint256 firstPrice,
        uint256 secondPrice,
        address to
    ) external payable {
        registrar_.registerReserve{value: firstPrice}(first, to);
        registrar_.registerReserve{value: secondPrice}(second, to);
    }
}

abstract contract ProquintBaseTest is Test {
    Proquint public registry;
    Registrar public registrar;
    UniversalResolver public resolver;
    NodeIndex public index;

    address public deployer = makeAddr("deployer");
    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");
    address public carol = makeAddr("carol");

    // Test proquint: 0x00010002 (already normalized: 0x0001 < 0x0002)
    bytes4 constant TEST_ID = bytes4(0x00010002);
    bytes27 constant TEST_SECRET = bytes27(uint216(42));
    uint256 constant CONTROL_ID = 0xffffffff;

    // ── Constants mirrored from Registrar/Registry ──
    uint256 constant MIN_COMMITMENT_AGE = 25 seconds;
    uint256 constant MAX_COMMITMENT_AGE = 25 minutes;
    uint256 constant COMMIT_FEE = 1e12; // 1 szabo
    uint256 constant PRICE_PER_YEAR = 0.000365 ether; // 1 szabo/day
    uint256 constant TWIN_MULTIPLIER = 5;
    uint64 constant GRACE_PERIOD = 300 days;
    uint64 constant PREMIUM_PERIOD = 65 days;
    uint64 constant DEFAULT_FEE = 7 days;
    uint256 constant REGISTRATION_PERIOD = 365 days;

    function setUp() public {
        vm.warp(1_700_000_000);
        registry = new Proquint(deployer);
        // Registrar is an abstract component of Proquint — the registrar IS the same contract.
        registrar = Registrar(address(registry));
        index = new NodeIndex(address(registry));
        resolver = new UniversalResolver(address(index));
        vm.prank(deployer);
        registry.setDefaultResolver(address(resolver));
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        vm.deal(carol, 100 ether);
    }

    // ── Helpers ─────────────────────────────────────────────────────

    function _makeInput(uint8 yrs, bytes4 id, bytes27 secret) internal pure returns (bytes32) {
        return bytes32(abi.encodePacked(yrs, id, secret));
    }

    function _commitAndRegister(address user, bytes4 id, uint8 yrs, bytes27 secret) internal returns (uint256 tokenId) {
        bytes4 ID = LibProquint.normalize(id);
        bytes32 input = _makeInput(yrs, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, user);
        vm.prank(user);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        uint256 fee = _estimateFee(yrs, ID);
        vm.prank(user);
        registrar.register{value: fee + 0.1 ether}(input);
        index.index(ID);
        tokenId = uint256(uint32(ID));
    }

    function _registerToReserve(address sender, address receiver, bytes4 id, bytes27 secret) internal {
        bytes4 ID = LibProquint.normalize(id);
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, receiver);
        vm.prank(sender);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        uint256 fee = _estimateFee(1, ID);
        // An unsolicited reserve mint requires the recipient to have opted in.
        _acceptReserves(receiver);
        vm.prank(sender);
        registrar.registerReserve{value: fee + 0.1 ether}(input, receiver);
        index.index(ID);
    }

    /// @dev Opt an address in to reserve/premium mints from someone else
    ///      (`registerReserve` / `registerPremium` with `to != msg.sender`).
    function _acceptReserves(address who) internal {
        vm.prank(who);
        registry.setAcceptsReserves(true);
    }

    function _estimateFee(uint8 yrs, bytes4 id) internal pure returns (uint256) {
        uint256 fee = ((uint256(1) << yrs) - 1) * PRICE_PER_YEAR;
        if (LibProquint.isTwin(id)) fee *= TWIN_MULTIPLIER;
        return fee;
    }

    function _ownerByNode(bytes32 node) internal view returns (address) {
        return index.ownerOfNode(node);
    }

    function _ownerById(bytes4 id) internal view returns (address) {
        return registry.ownerOfId(id);
    }

    function _resolverByNode(bytes32 node) internal view returns (address) {
        return index.resolverOfNode(node);
    }

    function _resolverById(bytes4 id) internal view returns (address) {
        return registry.resolverOfId(id);
    }

    function _tokenId(bytes4 id) internal pure returns (uint256) {
        return uint256(uint32(LibProquint.normalize(id)));
    }

}
