// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Proquint} from "src/Proquint.sol";
import {Registrar} from "src/Registrar.sol";
import {ReputationStake} from "src/stake/ReputationStake.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {Config} from "src/Config.sol";

contract ReputationStakeTest is Test {
    Proquint internal p;
    Registrar internal registrar;
    ReputationStake internal stake;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    bytes27 internal constant SECRET = bytes27(uint216(42));
    bytes4 internal constant ID = bytes4(0x00010002);

    uint256 internal constant COMMIT_FEE = 1e12;
    uint256 internal constant MIN_COMMIT = 25;
    uint256 internal constant FLOOR = 0.000365 ether;

    function setUp() public {
        vm.warp(1_700_000_000);
        p = new Proquint(address(this));
        registrar = Registrar(address(p));
        stake = new ReputationStake(address(p));
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
    }

    function _commit(address recipient) internal {
        bytes4 NID = LibProquint.normalize(ID);
        registrar.commit{value: COMMIT_FEE}(registrar.makeCommitment(NID, SECRET, recipient));
        vm.warp(block.timestamp + MIN_COMMIT + 1);
    }

    function _input(uint8 yrs) internal pure returns (bytes32) {
        return bytes32(abi.encodePacked(yrs, LibProquint.normalize(ID), SECRET));
    }

    function _renewInput(uint8 yrs) internal pure returns (bytes5) {
        return bytes5((uint40(yrs) << 32) | uint40(uint32(LibProquint.normalize(ID))));
    }

    /// @dev Register through the core as a primary, then clear it so transfers work.
    function _registerPrimary(address user) internal returns (uint256 tokenId) {
        _commit(user);
        vm.prank(user);
        registrar.register{value: FLOOR + 0.05 ether}(_input(1));
        tokenId = uint256(uint32(LibProquint.normalize(ID)));
        vm.prank(user);
        p.clearPrimary();
    }

    function _price(uint8 yrs) internal view returns (uint256) {
        return p.priceWei(yrs, LibProquint.isTwin(LibProquint.normalize(ID)));
    }

    /* ── credit ───────────────────────────────────────────────────── */

    function test_deposit_withdraw_onlyCreditOwner() public {
        vm.prank(alice);
        stake.deposit{value: 0.05 ether}(ID);
        assertEq(stake.weightOf(ID), 0.05 ether);
        assertEq(stake.creditOwner(uint32(LibProquint.normalize(ID))), alice);

        vm.prank(bob);
        vm.expectRevert(ReputationStake.NotCreditOwner.selector);
        stake.withdraw(ID, 0.01 ether);

        vm.prank(alice);
        stake.withdraw(ID, 0.02 ether);
        assertEq(stake.weightOf(ID), 0.03 ether);
        assertEq(address(stake).balance, 0.03 ether);
    }

    /* ── staked registration (calls registerReserve permissionlessly) ── */

    function test_registerWithStake_usesCredit() public {
        bytes4 NID = LibProquint.normalize(ID);
        vm.prank(alice);
        p.setAcceptsReserves(true);
        _commit(alice);
        vm.prank(alice);
        stake.deposit{value: 0.05 ether}(NID);

        uint256 price = _price(1);
        vm.prank(alice);
        stake.registerWithStake(_input(1));

        assertEq(p.ownerOfId(NID), alice);
        assertEq(stake.weightOf(NID), 0.05 ether - price);
        assertEq(address(stake).balance, 0.05 ether - price);
        // It is a reserve (not primary), exactly as the core's registerReserve path.
        assertEq(p.primaryOf(alice), 0);
    }

    function test_registerWithStake_requiresConsent() public {
        bytes4 NID = LibProquint.normalize(ID);
        _commit(alice);
        vm.prank(alice);
        stake.deposit{value: 0.05 ether}(NID);
        vm.prank(alice);
        vm.expectRevert(ReputationStake.RecipientNotOptedIn.selector);
        stake.registerWithStake(_input(1));
    }

    function test_registerWithStake_insufficientCredit() public {
        bytes4 NID = LibProquint.normalize(ID);
        vm.prank(alice);
        p.setAcceptsReserves(true);
        _commit(alice);
        vm.prank(alice);
        stake.deposit{value: 1}(NID);
        vm.prank(alice);
        vm.expectRevert(ReputationStake.InsufficientCredit.selector);
        stake.registerWithStake(_input(1));
    }

    /* ── staked renewal (permissionless auto-pay) ────────────────── */

    function test_renewWithStake_permissionlessAutopay() public {
        uint256 tokenId = _registerPrimary(alice);
        vm.prank(alice);
        stake.deposit{value: 0.05 ether}(ID);
        uint64 exp = p.expiry(tokenId);
        uint256 remaining = uint256(exp) - block.timestamp;
        uint256 price = p.renewPriceWei(1, remaining, LibProquint.isTwin(ID));

        uint256 before = stake.weightOf(ID);
        vm.prank(bob); // keeper: not the owner
        stake.renewWithStake(_renewInput(1));

        assertGt(p.expiry(tokenId), exp);
        assertEq(stake.weightOf(ID), before - price);
        assertEq(p.ownerOfId(ID), alice);
    }

    function test_renewWithStake_stopsAfterSale() public {
        uint256 tokenId = _registerPrimary(alice);
        vm.prank(alice);
        stake.deposit{value: 0.05 ether}(ID);
        vm.prank(alice);
        p.transferFrom(alice, bob, tokenId);

        vm.prank(bob);
        vm.expectRevert(ReputationStake.NotDepositorsName.selector);
        stake.renewWithStake(_renewInput(1));

        // The original depositor can still recover the credit.
        vm.prank(alice);
        stake.withdraw(ID, 0.05 ether);
    }

    function test_renewWithStake_requiresRegistration() public {
        vm.prank(alice);
        stake.deposit{value: 0.05 ether}(ID);
        vm.expectRevert(ReputationStake.NotDepositorsName.selector);
        stake.renewWithStake(_renewInput(1));
    }

    /* ── fuzz ────────────────────────────────────────────────────── */

    function testFuzz_depositWithdraw_roundTrip(uint96 amount) public {
        amount = uint96(bound(amount, 1, 50 ether));
        vm.prank(alice);
        stake.deposit{value: amount}(ID);
        uint256 held = stake.weightOf(ID);
        vm.prank(alice);
        stake.withdraw(ID, held);
        assertEq(stake.weightOf(ID), 0);
        assertEq(address(stake).balance, 0);
    }
}
