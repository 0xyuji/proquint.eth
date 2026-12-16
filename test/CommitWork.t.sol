// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Config} from "src/Config.sol";
import {Proquint} from "src/Proquint.sol";
import {Registrar} from "src/Registrar.sol";

/// @notice Fixed, revealable PoW vectors for the three registration entry points.
/// @dev Generated once for the fixed CREATE deployment, chain 31337 and the addresses below.
///      Keep the contract address and digest assertions: changing the domain invalidates the
///      vectors rather than silently weakening these tests to zero difficulty.
contract CommitWorkTest is Test {
    address internal constant DEPLOYER = address(0xbeef);
    address internal constant ALICE = address(0xa11ce);
    address internal constant BOB = address(0xb0b);
    address internal constant CAROL = address(0xca401);
    address internal constant CORE = 0x29ced945BB6A5acc52d2A29C7c7e8E5f84Cf299d;

    bytes4 internal constant PRIMARY_ID = 0x00010002;
    bytes4 internal constant RESERVE_ID = 0x00030004;
    bytes4 internal constant PREMIUM_ID = 0x00050006;
    bytes27 internal constant PRIMARY_SECRET = bytes27(uint216(0x96));
    bytes27 internal constant RESERVE_SECRET = bytes27(uint216(0x5e7));
    bytes27 internal constant PREMIUM_SETUP_SECRET = bytes27(uint216(0x1391));
    bytes27 internal constant PREMIUM_SECRET = bytes27(uint216(0x124));
    bytes32 internal constant PRIMARY_COMMITMENT =
        0x92fed8b7ed9b5dc7641588da98761c7d662ebff2d2aa37fbf630a276158733b8;
    bytes32 internal constant RESERVE_COMMITMENT =
        0xa06678a1c20f6bc375ec4b0daefc633ed5ccb8d9f17b853da1a3c3e0c8dc95df;
    bytes32 internal constant PREMIUM_SETUP_COMMITMENT =
        0x8a03dc824b7da56a36d5c371e807419ef3df10cd7def408e350648172ce1dfb5;
    bytes32 internal constant PREMIUM_COMMITMENT =
        0xbde6a6f9a61cd51f357bfd3b445a3edf742e0511d4aa523880bfca7e5fa64603;

    Proquint internal core;
    Registrar internal registrar;

    function setUp() public {
        vm.warp(1_700_000_000);
        vm.chainId(31337);
        vm.prank(DEPLOYER);
        core = new Proquint(DEPLOYER);
        assertEq(address(core), CORE, "PoW vector deployment changed");
        registrar = Registrar(address(core));
        vm.prank(DEPLOYER);
        core.setCommitmentDifficulty(12, 12);
        vm.deal(ALICE, 100 ether);
        vm.deal(BOB, 100 ether);
        vm.deal(CAROL, 100 ether);
    }

    function _vector(bytes4 id, bytes27 secret, address recipient, address sender, bytes32 commitment)
        internal
        view
    {
        assertEq(registrar.makeCommitment(id, secret, recipient), commitment, "commitment preimage changed");
        assertEq(
            uint256(keccak256(abi.encodePacked(commitment, sender))) >> 244,
            0,
            "sender work does not meet 12 bits"
        );
    }

    function _input(bytes4 id, bytes27 secret) internal pure returns (bytes32) {
        return bytes32(abi.encodePacked(uint8(1), id, secret));
    }

    function test_primary_commitAndReveal_afterDifficultyChange() public {
        _vector(PRIMARY_ID, PRIMARY_SECRET, ALICE, ALICE, PRIMARY_COMMITMENT);
        vm.prank(BOB);
        vm.expectRevert(Config.InsufficientWork.selector);
        registrar.commit(PRIMARY_COMMITMENT);
        vm.prank(ALICE);
        registrar.commit(PRIMARY_COMMITMENT);

        // A stricter setting cannot invalidate a commitment that already passed at submission.
        vm.prank(DEPLOYER);
        core.setCommitmentDifficulty(32, 32);
        vm.prank(ALICE);
        vm.expectRevert(Config.InsufficientWork.selector);
        registrar.commit(RESERVE_COMMITMENT);
        vm.warp(block.timestamp + registrar.MIN_COMMITMENT_AGE());
        uint256 price = core.priceWei(1);
        vm.prank(ALICE);
        registrar.register{value: price}(_input(PRIMARY_ID, PRIMARY_SECRET));
        assertEq(core.ownerOf(uint256(uint32(PRIMARY_ID))), ALICE);
        assertEq(core.primaryOf(ALICE), PRIMARY_ID);
        assertEq(registrar.commitments(PRIMARY_COMMITMENT), 0);
    }

    function test_reserve_commitAndReveal_forDifferentRecipient() public {
        _vector(RESERVE_ID, RESERVE_SECRET, BOB, ALICE, RESERVE_COMMITMENT);
        vm.prank(ALICE);
        registrar.commit(RESERVE_COMMITMENT);
        vm.warp(block.timestamp + registrar.MIN_COMMITMENT_AGE());
        uint256 price = core.priceWei(1);
        vm.prank(ALICE);
        registrar.registerTo{value: price}(_input(RESERVE_ID, RESERVE_SECRET), BOB);
        assertEq(core.ownerOf(uint256(uint32(RESERVE_ID))), BOB);
        assertEq(core.primaryOf(BOB), bytes4(0));
        assertEq(registrar.commitments(RESERVE_COMMITMENT), 0);
    }

    function test_premium_commitAndReveal_afterRejection() public {
        _vector(PREMIUM_ID, PREMIUM_SETUP_SECRET, BOB, ALICE, PREMIUM_SETUP_COMMITMENT);
        _vector(PREMIUM_ID, PREMIUM_SECRET, CAROL, CAROL, PREMIUM_COMMITMENT);
        vm.prank(ALICE);
        registrar.commit(PREMIUM_SETUP_COMMITMENT);
        vm.warp(block.timestamp + registrar.MIN_COMMITMENT_AGE());
        uint256 price = core.priceWei(1);
        vm.prank(ALICE);
        registrar.registerTo{value: price}(_input(PREMIUM_ID, PREMIUM_SETUP_SECRET), BOB);
        vm.prank(BOB);
        registrar.burn(PREMIUM_ID);

        uint256 premiumAt = uint256(core.expiry(uint256(uint32(PREMIUM_ID)))) + core.GRACE_PERIOD() + 1;
        vm.warp(premiumAt - registrar.MIN_COMMITMENT_AGE());
        vm.prank(CAROL);
        registrar.commit(PREMIUM_COMMITMENT);
        vm.warp(premiumAt);
        vm.prank(CAROL);
        registrar.registerPremium{value: 66 ether}(_input(PREMIUM_ID, PREMIUM_SECRET));
        assertEq(core.ownerOf(uint256(uint32(PREMIUM_ID))), CAROL);
        assertEq(core.primaryOf(CAROL), PREMIUM_ID);
        assertEq(registrar.commitments(PREMIUM_COMMITMENT), 0);
    }

    function test_commit_rejectsEther() public {
        _vector(PRIMARY_ID, PRIMARY_SECRET, ALICE, ALICE, PRIMARY_COMMITMENT);
        vm.prank(ALICE);
        (bool ok, bytes memory reason) =
            address(registrar).call{value: 1 wei}(abi.encodeCall(Registrar.commit, (PRIMARY_COMMITMENT)));
        assertFalse(ok, "nonpayable commit accepted ETH");
        assertEq(reason.length, 0, "unexpected revert instead of nonpayable guard");
        assertEq(registrar.commitments(PRIMARY_COMMITMENT), 0);
    }
}
