// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Proquint} from "src/Proquint.sol";
import {Registrar} from "src/Registrar.sol";
import {NodeIndex} from "src/NodeIndex.sol";
import {UniversalResolver} from "src/Resolver.sol";
import {ReputationStake} from "src/stake/ReputationStake.sol";
import {LibProquint} from "src/utils/LibProquint.sol";

/// @notice Shared deployment + registration helpers for the contract test suites.
/// @dev Kept deliberately small: tests build their own scenarios on top of this fixture.
abstract contract CoreFixture is Test {
    Proquint internal registry;
    Registrar internal registrar;
    NodeIndex internal index;
    UniversalResolver internal resolver;
    ReputationStake internal stake;

    address internal deployer = makeAddr("deployer");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");

    bytes4 internal constant TEST_ID = bytes4(0x00010002);
    bytes27 internal constant TEST_SECRET = bytes27(uint216(42));

    uint256 internal constant COMMIT_FEE = 1e12; // 1 szabo
    uint256 internal constant MIN_COMMITMENT_AGE = 25;
    uint256 internal constant MAX_COMMITMENT_AGE = 25 minutes;
    uint256 internal constant FLOOR = 0.000365 ether; // 1 szabo/day
    uint256 internal constant REGISTRATION_PERIOD = 365 days;
    uint64 internal constant GRACE_PERIOD = 300 days;
    uint64 internal constant PREMIUM_PERIOD = 65 days;
    uint256 internal constant MAX_YEARS = 12;
    uint256 internal constant TWIN_MULTIPLIER = 5;

    function setUp() public virtual {
        vm.warp(1_700_000_000);
        registry = new Proquint(deployer);
        registrar = Registrar(address(registry));
        index = new NodeIndex(address(registry));
        resolver = new UniversalResolver(address(index));
        stake = new ReputationStake(address(registry));
        vm.prank(deployer);
        registry.setDefaultResolver(address(resolver));
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        vm.deal(carol, 100 ether);
    }

    /* ── encoding ─────────────────────────────────────────────────── */

    function _input(bytes4 id, bytes27 secret, uint8 yrs) internal pure returns (bytes32) {
        return bytes32(abi.encodePacked(yrs, LibProquint.normalize(id), secret));
    }

    function _renewInput(bytes4 id, uint8 yrs) internal pure returns (bytes5) {
        return bytes5((uint40(yrs) << 32) | uint40(uint32(LibProquint.normalize(id))));
    }

    function _tokenId(bytes4 id) internal pure returns (uint256) {
        return uint256(uint32(LibProquint.normalize(id)));
    }

    /* ── pricing ──────────────────────────────────────────────────── */

    function _estimateFee(uint8 yrs, bytes4 id) internal pure returns (uint256 fee) {
        fee = ((uint256(1) << yrs) - 1) * FLOOR;
        if (LibProquint.isTwin(LibProquint.normalize(id))) fee *= TWIN_MULTIPLIER;
    }

    function _price(uint8 yrs, bytes4 id) internal view returns (uint256) {
        return registry.priceWei(yrs, LibProquint.isTwin(LibProquint.normalize(id)));
    }

    function _renewPrice(bytes4 id, uint256 remaining) internal view returns (uint256) {
        return registry.renewPriceWei(1, remaining, LibProquint.isTwin(LibProquint.normalize(id)));
    }

    /* ── registration ─────────────────────────────────────────────── */

    function _commit(bytes4 id, bytes27 secret, address recipient) internal {
        bytes4 ID = LibProquint.normalize(id);
        registrar.commit{value: COMMIT_FEE}(registrar.makeCommitment(ID, secret, recipient));
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
    }

    function _registerPrimary(address user, bytes4 id, bytes27 secret) internal returns (uint256 tokenId) {
        bytes4 ID = LibProquint.normalize(id);
        _commit(ID, secret, user);
        vm.prank(user);
        registrar.register{value: _estimateFee(1, ID) + 0.05 ether}(_input(ID, secret, 1));
        index.index(ID);
        return _tokenId(ID);
    }

    function _registerReserve(address sender, address receiver, bytes4 id, bytes27 secret) internal {
        bytes4 ID = LibProquint.normalize(id);
        _commit(ID, secret, receiver);
        _acceptReserves(receiver);
        vm.prank(sender);
        registrar.registerReserve{value: _estimateFee(1, ID) + 0.05 ether}(_input(ID, secret, 1), receiver);
        index.index(ID);
    }

    function _acceptReserves(address who) internal {
        vm.prank(who);
        registry.setAcceptsReserves(true);
    }
}
