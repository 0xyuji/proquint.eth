// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {CoreFixture} from "./CoreFixture.sol";
import {ReputationStake} from "src/stake/ReputationStake.sol";
import {LibProquint} from "src/utils/LibProquint.sol";

contract ReputationStakeTest is CoreFixture {
    function test_constructor_revert_zeroAndNonContract() public {
        vm.expectRevert(ReputationStake.ZeroAddress.selector);
        new ReputationStake(address(0));
        vm.expectRevert(ReputationStake.NotAContract.selector);
        new ReputationStake(alice);
    }

    function test_depositWithdraw_revert_zeroAndInsufficient() public {
        vm.prank(alice);
        vm.expectRevert(ReputationStake.ZeroAmount.selector);
        stake.deposit{value: 0}(TEST_ID);
        vm.prank(alice);
        vm.expectRevert(ReputationStake.ZeroAmount.selector);
        stake.withdraw(TEST_ID, 0);
        vm.prank(alice);
        stake.deposit{value: 0.01 ether}(TEST_ID);
        vm.prank(alice);
        vm.expectRevert(ReputationStake.InsufficientCredit.selector);
        stake.withdraw(TEST_ID, 0.02 ether);
    }

    function test_deposit_revert_overflow() public {
        uint256 max = type(uint128).max;
        vm.deal(alice, uint256(max) + 1);
        vm.prank(alice);
        stake.deposit{value: max}(TEST_ID);
        vm.prank(alice);
        vm.expectRevert(ReputationStake.ZeroAmount.selector);
        stake.deposit{value: 1}(TEST_ID);
    }

    function test_registerWithStake_revert_notCreditOwner() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        _commit(ID, TEST_SECRET, bob);
        vm.prank(bob);
        stake.deposit{value: 0.05 ether}(ID);
        vm.prank(alice);
        vm.expectRevert(ReputationStake.NotCreditOwner.selector);
        stake.registerWithStake(_input(ID, TEST_SECRET, 1));
    }

    function test_deposit_withdraw_onlyCreditOwner() public {
        vm.prank(alice);
        stake.deposit{value: 0.05 ether}(TEST_ID);
        assertEq(stake.weightOf(TEST_ID), 0.05 ether);
        assertEq(stake.creditOwner(LibProquint.normalize(TEST_ID)), alice);

        vm.prank(bob);
        vm.expectRevert(ReputationStake.NotCreditOwner.selector);
        stake.withdraw(TEST_ID, 0.01 ether);

        vm.prank(alice);
        stake.withdraw(TEST_ID, 0.02 ether);
        assertEq(stake.weightOf(TEST_ID), 0.03 ether);
        assertEq(address(stake).balance, 0.03 ether);
    }

    function test_registerWithStake_usesCredit() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        _commit(ID, TEST_SECRET, alice);
        vm.prank(alice);
        stake.deposit{value: 0.05 ether}(ID);

        uint256 price = _price(1, ID);
        vm.prank(alice);
        stake.registerWithStake(_input(ID, TEST_SECRET, 1));

        assertEq(registry.ownerOfId(ID), alice);
        assertEq(stake.weightOf(ID), 0.05 ether - price);
        assertEq(address(stake).balance, 0.05 ether - price);
        assertEq(registry.primaryOf(alice), bytes4(0));
    }

    function test_registerWithStake_needsNoConsent() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        _commit(ID, TEST_SECRET, alice);
        vm.prank(alice);
        stake.deposit{value: 0.05 ether}(ID);
        vm.prank(alice);
        stake.registerWithStake(_input(ID, TEST_SECRET, 1));
        assertEq(registry.ownerOfId(ID), alice);
    }

    function test_registerWithStake_insufficientCredit() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        _commit(ID, TEST_SECRET, alice);
        vm.prank(alice);
        stake.deposit{value: 1}(ID);
        vm.prank(alice);
        vm.expectRevert(ReputationStake.InsufficientCredit.selector);
        stake.registerWithStake(_input(ID, TEST_SECRET, 1));
    }

    function test_renewWithStake_permissionlessAutopay() public {
        uint256 tokenId = _registerPrimary(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        stake.deposit{value: 0.05 ether}(TEST_ID);
        uint64 exp = registry.expiry(tokenId);
        uint256 price = registry.renewPriceWei(1, uint256(exp) - block.timestamp);

        uint256 before = stake.weightOf(TEST_ID);
        vm.prank(bob);
        stake.renewWithStake(_renewInput(TEST_ID, 1));

        assertGt(registry.expiry(tokenId), exp);
        assertEq(stake.weightOf(TEST_ID), before - price);
        assertEq(registry.ownerOfId(TEST_ID), alice);
    }

    function test_renewWithStake_stopsAfterSale() public {
        uint256 tokenId = _registerPrimary(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        stake.deposit{value: 0.05 ether}(TEST_ID);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId);

        vm.prank(bob);
        vm.expectRevert(ReputationStake.NotDepositorsName.selector);
        stake.renewWithStake(_renewInput(TEST_ID, 1));

        vm.prank(alice);
        stake.withdraw(TEST_ID, 0.05 ether);
    }

    function test_renewWithStake_requiresRegistration() public {
        vm.prank(alice);
        stake.deposit{value: 0.05 ether}(TEST_ID);
        vm.expectRevert(ReputationStake.NotDepositorsName.selector);
        stake.renewWithStake(_renewInput(TEST_ID, 1));
    }

    function test_secondFunder_cannotDepositOrWithdraw() public {
        vm.prank(alice);
        stake.deposit{value: 0.02 ether}(TEST_ID);
        assertEq(stake.creditOwner(LibProquint.normalize(TEST_ID)), alice);

        // A third party can neither top up nor withdraw the bucket.
        vm.prank(bob);
        vm.expectRevert(ReputationStake.NotCreditOwner.selector);
        stake.deposit{value: 0.01 ether}(TEST_ID);
        vm.prank(bob);
        vm.expectRevert(ReputationStake.NotCreditOwner.selector);
        stake.withdraw(TEST_ID, 0.01 ether);

        vm.prank(alice);
        stake.deposit{value: 0.01 ether}(TEST_ID);
        vm.prank(alice);
        stake.withdraw(TEST_ID, 0.03 ether);
        assertEq(stake.weightOf(TEST_ID), 0);
    }

    function test_renewWithStake_worksInGrace() public {
        uint256 tokenId = _registerPrimary(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        stake.deposit{value: 0.05 ether}(TEST_ID);
        uint64 exp = registry.expiry(tokenId);
        vm.warp(uint256(exp) + 1); // grace: ownerOfId is 0, raw owner still alice

        vm.prank(bob);
        stake.renewWithStake(_renewInput(TEST_ID, 1));
        assertGt(registry.expiry(tokenId), exp);
    }

    function test_keeperCannotChooseMultiYear() public {
        _registerPrimary(alice, TEST_ID, TEST_SECRET);
        vm.prank(alice);
        stake.deposit{value: 1 ether}(TEST_ID);

        vm.prank(bob);
        vm.expectRevert(ReputationStake.KeeperLimitedToOneYear.selector);
        stake.renewWithStake(_renewInput(TEST_ID, 2));

        // The credit owner may choose the term.
        vm.prank(alice);
        stake.renewWithStake(_renewInput(TEST_ID, 2));
    }

    function test_fullLifecycle_registerRenewSell() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        _commit(ID, TEST_SECRET, alice);
        vm.prank(alice);
        stake.deposit{value: 0.05 ether}(ID);
        vm.prank(alice);
        stake.registerWithStake(_input(ID, TEST_SECRET, 1));
        assertEq(registry.ownerOfId(ID), alice);

        // Keeper renews from credit.
        vm.prank(bob);
        stake.renewWithStake(_renewInput(ID, 1));

        // Sale: the credit stops paying, and the seller recovers the remainder.
        uint256 tokenId = _tokenId(ID);
        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId);
        vm.prank(bob);
        vm.expectRevert(ReputationStake.NotDepositorsName.selector);
        stake.renewWithStake(_renewInput(ID, 1));

        uint256 left = stake.weightOf(ID);
        vm.prank(alice);
        stake.withdraw(ID, left);
        assertEq(stake.weightOf(ID), 0);
        assertEq(stake.creditOwner(ID), alice);
    }

    function testFuzz_depositWithdraw_roundTrip(uint96 amount) public {
        amount = uint96(bound(amount, 1, 50 ether));
        vm.prank(alice);
        stake.deposit{value: amount}(TEST_ID);
        uint256 held = stake.weightOf(TEST_ID);
        vm.prank(alice);
        stake.withdraw(TEST_ID, held);
        assertEq(stake.weightOf(TEST_ID), 0);
        assertEq(address(stake).balance, 0);
    }

    function testFuzz_renewWithStake_chargesQuote(uint96 credit) public {
        uint256 tokenId = _registerPrimary(alice, TEST_ID, TEST_SECRET);
        credit = uint96(bound(credit, 1, 5 ether));
        vm.prank(alice);
        stake.deposit{value: credit}(TEST_ID);

        uint64 exp = registry.expiry(tokenId);
        uint256 price = registry.renewPriceWei(1, uint256(exp) - block.timestamp);

        if (credit < price) {
            vm.prank(bob);
            vm.expectRevert(ReputationStake.InsufficientCredit.selector);
            stake.renewWithStake(_renewInput(TEST_ID, 1));
            return;
        }
        vm.prank(bob);
        stake.renewWithStake(_renewInput(TEST_ID, 1));
        assertEq(stake.weightOf(TEST_ID), credit - price);
        assertGt(registry.expiry(tokenId), exp);
    }
}
