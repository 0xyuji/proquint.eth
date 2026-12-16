// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {
    ProquintBaseTest,
    ERC721Acceptor,
    ERC721Rejector,
    BatchTransferCaller,
    BatchRegistrarCaller
} from "./ProquintBase.sol";
import {Config} from "src/Config.sol";
import {Registry} from "src/Registry.sol";
import {Registrar} from "src/Registrar.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {Vm} from "forge-std/Vm.sol";

/// @dev Test-only external caller: proves public renewals can be grouped without a core role.
contract BatchRenewProbe {
    function renewTwo(Registrar core, bytes5 first, bytes5 second, uint256 firstPrice, uint256 secondPrice)
        external
        payable
    {
        require(msg.value == firstPrice + secondPrice, "incorrect payment");
        core.renew{value: firstPrice}(first);
        core.renew{value: secondPrice}(second);
    }
}

contract RenewRefundBurnProbe {
    Registrar immutable core;
    bytes4 immutable id;
    bool public burned;

    constructor(Registrar core_, bytes4 id_) {
        core = core_;
        id = id_;
    }

    function renewWithRefund(bytes5 input) external payable {
        core.renew{value: msg.value}(input);
    }

    receive() external payable {
        if (burned) return;
        burned = true;
        core.burn(id);
    }
}

contract WithdrawCallbackProbe {
    Registrar immutable core;
    address immutable nextOwner;

    constructor(Registrar core_, address nextOwner_) {
        core = core_;
        nextOwner = nextOwner_;
    }

    function withdraw() external {
        core.withdraw();
    }

    receive() external payable {
        Config(address(core)).transferOwnership(nextOwner);
    }
}

contract LifecycleTest is ProquintBaseTest {
    // ── Reject reserve ──────────────────────────────────────────────

    function test_burn() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint256 balBefore = bob.balance;
        vm.prank(bob);
        registrar.burn(ID);

        assertEq(registry.balanceOf(bob), 0);
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.ownerOf(_tokenId(ID));
        assertEq(bob.balance, balBefore + PRICE_PER_YEAR, "365 unused base days refunded");
    }

    function test_burn_thenReregister_keepsNodeIndex() public {
        // The optional NodeIndex caches a deterministic node -> ID independently of ownership.
        // A burn and later re-registration must still resolve the indexed node to the new owner.
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 node = LibProquint.namehash4(ID);
        vm.prank(bob);
        registrar.burn(ID);
        assertEq(_ownerByNode(node), address(0), "burned record is not live");

        vm.warp(uint256(registry.expiry(_tokenId(ID))) + registrar.PREMIUM_END() + 1);
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertEq(_ownerByNode(node), alice, "node resolves after re-register");
        assertEq(registry.getNode(ID), node);
        assertEq(registry.ownerOf(tokenId), alice);
    }

    function test_burn_floor_andBalanceFundedPayout() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 id = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(uint256(uint32(id)));
        vm.warp(uint256(exp) - 1 days);
        assertEq(registrar.refundQuote(id), 30 * registrar.PRICE_PER_DAY(), "30-day floor");

        // Refunds are paid from the contract balance, so an earlier full withdrawal can
        // leave too little to pay the quote. The burn still succeeds.
        vm.prank(deployer);
        registrar.withdraw();
        assertEq(address(registrar).balance, 0);
        uint256 before = bob.balance;
        vm.prank(bob);
        registrar.burn(id);
        assertEq(bob.balance, before, "underfunded refund pays the available balance");
        assertEq(registrar.refundQuote(id), 0);
    }

    function test_burn_payoutMatchesQuote_atDayBoundary() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 id = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(uint256(uint32(id)));
        vm.warp(uint256(exp) - 30 days - 1);
        uint256 quoted = registrar.refundQuote(id);
        assertEq(quoted, 31 * registrar.PRICE_PER_DAY(), "one second rounds up to a full day");
        uint256 before = bob.balance;
        vm.prank(bob);
        registrar.burn(id);
        assertEq(bob.balance - before, quoted, "burn payout must match the public quote when funded");
    }

    function test_burnedReserve_waitThenPremium_selfOnly() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 id = LibProquint.normalize(TEST_ID);
        uint256 tokenId = uint256(uint32(id));
        vm.prank(bob);
        registrar.burn(id);
        assertEq(uint256(registry.phase(id)), uint256(Registry.Phase.BurnWait));
        assertFalse(registry.available(id));
        assertEq(registry.ownerOfId(id), address(0));
        bytes5 renewal = bytes5(abi.encodePacked(uint8(1), id));
        vm.expectRevert(Config.NotMinted.selector);
        registrar.renew{value: 1 ether}(renewal);
        bytes27 secret = bytes27(uint216(99));
        bytes32 input = _makeInput(1, id, secret);
        bytes32 commitment = registrar.makeCommitment(id, secret, carol);
        uint256 waitEnd = uint256(registry.expiry(uint256(uint32(id)))) + GRACE_PERIOD;
        vm.warp(waitEnd - MIN_COMMITMENT_AGE - 1);
        vm.deal(carol, 100 ether);
        vm.prank(carol);
        registrar.commit(commitment);
        vm.warp(waitEnd - 1);
        vm.prank(carol);
        vm.expectRevert(Config.NotInPremiumPeriod.selector);
        registrar.registerPremium{value: 66 ether}(input);
        vm.warp(waitEnd);
        assertEq(uint256(registry.phase(id)), uint256(Registry.Phase.BurnWait));
        vm.prank(carol);
        vm.expectRevert(Config.NotInPremiumPeriod.selector);
        registrar.registerPremium{value: 66 ether}(input);
        vm.warp(waitEnd + 1); // the standard half-open seam needs one second past the boundary
        assertEq(uint256(registry.phase(id)), uint256(Registry.Phase.Premium));
        vm.prank(carol);
        registrar.registerPremium{value: 66 ether}(input);
        assertEq(registry.ownerOf(tokenId), carol);
        assertEq(registry.primaryOf(carol), LibProquint.normalize(TEST_ID));
        assertEq(registry.totalSupply(), 1);
    }

    function test_burnedReserve_freeAfterPremium() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 id = LibProquint.normalize(TEST_ID);
        vm.prank(bob);
        registrar.burn(id);
        uint256 freeAt = uint256(registry.expiry(uint256(uint32(id)))) + registrar.PREMIUM_END();
        vm.warp(freeAt - 1);
        assertEq(uint256(registry.phase(id)), uint256(Registry.Phase.Premium));
        assertFalse(registry.available(id));
        vm.warp(freeAt);
        assertEq(uint256(registry.phase(id)), uint256(Registry.Phase.Free));
        assertTrue(registry.available(id));
        assertEq(registry.expiry(id), 0);
        _commitAndRegister(alice, id, 1, TEST_SECRET);
        assertEq(registry.ownerOfId(id), alice);
    }

    function test_reclaim_keepsNodeIndex() public {
        // Reclaim path takes over a lapsed record; the node entry already exists and is not
        // rewritten. Reading it through the node view must still resolve to the new owner.
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 node = LibProquint.namehash4(ID);
        uint64 exp = registry.expiry(tokenId);
        vm.warp(exp + GRACE_PERIOD + PREMIUM_PERIOD);

        _commitAndRegister(bob, TEST_ID, 1, TEST_SECRET);
        assertEq(_ownerByNode(node), bob, "node resolves after reclaim");
        assertEq(registry.getNode(ID), node);
    }

    function test_burn_revert_primaryLocked() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(alice);
        vm.expectRevert(Config.PrimaryLocked.selector);
        registrar.burn(ID);
        assertEq(registry.ownerOf(tokenId), alice);
    }

    function test_burn_revert_inGrace() public {
        // Burning mid-lifecycle would skip the premium window and allow base-price re-registration.
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + 1);
        vm.prank(bob);
        vm.expectRevert(Config.Expired.selector);
        registrar.burn(ID);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
    }

    function test_burn_revert_inPremium() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + 1);
        vm.prank(bob);
        vm.expectRevert(Config.Expired.selector);
        registrar.burn(ID);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
    }

    function test_burn_whenFree_stillWorks() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + PREMIUM_PERIOD + 1);
        vm.prank(bob);
        registrar.burn(ID);
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.ownerOf(_tokenId(ID));
    }

    // ── Renew ───────────────────────────────────────────────────────

    function test_renew() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 oldExpiry = registry.expiry(ID);
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(alice);
        registrar.renew{value: 1 ether}(renewInput);
        assertEq(registry.expiry(ID), oldExpiry + REGISTRATION_PERIOD);
    }

    function test_renew_anyoneCanPay() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(carol);
        registrar.renew{value: 1 ether}(renewInput);
        assertEq(registry.ownerOf(_tokenId(ID)), alice, "ownership unchanged");
    }

    function test_renew_refundBurn_emitsRenewalBeforeBurn() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 id = LibProquint.normalize(TEST_ID);
        RenewRefundBurnProbe payer = new RenewRefundBurnProbe(registrar, id);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.transferFrom(alice, address(payer), tokenId);

        vm.deal(address(this), 1 ether);
        vm.recordLogs();
        payer.renewWithRefund{value: 1 ether}(bytes5(abi.encodePacked(uint8(1), id)));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertTrue(payer.burned(), "refund callback burned the reserve");
        assertEq(logs.length, 3);
        assertEq(logs[0].topics[0], keccak256("Renewed(bytes4,uint64)"));
        assertEq(logs[1].topics[0], keccak256("Transfer(address,address,uint256)"));
        assertEq(logs[2].topics[0], keccak256("Burned(bytes4,address,uint256,uint64)"));
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.ownerOf(tokenId);
    }

    function test_withdraw_emitsBeforeOwnerCallback() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        WithdrawCallbackProbe recipient = new WithdrawCallbackProbe(registrar, bob);
        vm.prank(deployer);
        registry.transferOwnership(address(recipient));

        vm.recordLogs();
        recipient.withdraw();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 2);
        assertEq(logs[0].topics[0], keccak256("FeesWithdrawn(address,uint256)"));
        assertEq(logs[1].topics[0], keccak256("OwnershipTransferred(address,address)"));
        assertEq(registry.owner(), bob);
    }

    function test_renew_twoYearRegistration_atOneYearRemaining() public {
        _commitAndRegister(alice, TEST_ID, 2, TEST_SECRET);
        bytes4 id = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(uint256(uint32(id)));
        assertEq(exp - block.timestamp, 2 * REGISTRATION_PERIOD);
        vm.warp(uint256(exp) - REGISTRATION_PERIOD);
        bytes5 input = bytes5(abi.encodePacked(uint8(1), id));
        // The warp target leaves exactly one registration period; quote that boundary explicitly.
        uint256 quote = registrar.renewPriceWei(1, REGISTRATION_PERIOD);
        assertEq(quote, 2 * PRICE_PER_YEAR, "exact one-year remaining costs 2P");
        vm.prank(bob); // attendance is paid, not restricted to owner
        registrar.renew{value: quote}(input);
        assertEq(registry.expiry(uint256(uint32(id))), exp + REGISTRATION_PERIOD);
    }

    function test_renew_twoYearRegistration_justUnderOneYearRemaining() public {
        _commitAndRegister(alice, TEST_ID, 2, TEST_SECRET);
        bytes4 id = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(uint256(uint32(id)));
        vm.warp(uint256(exp) - REGISTRATION_PERIOD + 1);
        bytes5 input = bytes5(abi.encodePacked(uint8(1), id));
        uint256 quote = registrar.renewPriceWei(1, REGISTRATION_PERIOD - 1);
        assertEq(quote, PRICE_PER_YEAR, "one second later costs P");
        vm.prank(bob);
        registrar.renew{value: quote}(input);
        assertEq(registry.expiry(uint256(uint32(id))), exp + REGISTRATION_PERIOD);
    }

    function test_renew_externalBatchNeedsNoSpecialAccess() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 second = LibProquint.normalize(bytes4(0x00030004));
        _registerToReserve(bob, bob, second, bytes27(uint216(44)));
        bytes4 first = LibProquint.normalize(TEST_ID);
        uint64 firstExpiry = registry.expiry(uint256(uint32(first)));
        uint64 secondExpiry = registry.expiry(uint256(uint32(second)));
        uint256 firstRemaining = firstExpiry - block.timestamp;
        uint256 secondRemaining = secondExpiry - block.timestamp;
        uint256 firstPrice = registrar.renewPriceWei(1, firstRemaining);
        uint256 secondPrice = registrar.renewPriceWei(1, secondRemaining);
        BatchRenewProbe caller = new BatchRenewProbe();
        caller.renewTwo{value: firstPrice + secondPrice}(
            registrar,
            bytes5(abi.encodePacked(uint8(1), first)),
            bytes5(abi.encodePacked(uint8(1), second)),
            firstPrice,
            secondPrice
        );
        assertEq(registry.expiry(uint256(uint32(first))), firstExpiry + REGISTRATION_PERIOD);
        assertEq(registry.expiry(uint256(uint32(second))), secondExpiry + REGISTRATION_PERIOD);
        assertEq(registry.ownerOfId(first), alice);
        assertEq(registry.ownerOfId(second), bob);
    }

    function test_renew_revert_notMinted() public {
        // The kernel is the single enforcement point: an unminted name reverts NotMinted.
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(alice);
        vm.expectRevert(Config.NotMinted.selector);
        registrar.renew{value: 1 ether}(renewInput);
    }

    function test_renew_revert_pastGrace() public {
        // Past grace the kernel reverts Expired — the Registrar adds no duplicate gate.
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + 1);
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(alice);
        vm.expectRevert(Config.Expired.selector);
        registrar.renew{value: 1 ether}(renewInput);
    }

    function test_renew_inGrace() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        vm.warp(exp + 1 days);

        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(alice);
        registrar.renew{value: 1 ether}(renewInput);

        // Renewal extends the existing term rather than granting elapsed grace time for free.
        assertEq(registry.expiry(ID), exp + uint64(REGISTRATION_PERIOD));
    }

    function test_renew_atGraceBoundary_renewStillWorks() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        // Exactly at `expiry + GRACE` the name is still in grace, so `renew` is accepted.
        vm.warp(uint256(exp) + GRACE_PERIOD);

        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(alice);
        registrar.renew{value: 1 ether}(renewInput);
        assertEq(registry.expiry(ID), exp + uint64(REGISTRATION_PERIOD));
        // Renewal is anchored to the old expiry, so a last-second-of-grace renewal yields only
        // `1 year - GRACE` of forward coverage for a full year's price (ENS-standard).
        assertEq(uint256(registry.expiry(ID)) - block.timestamp, REGISTRATION_PERIOD - uint256(GRACE_PERIOD));
    }

    function test_renew_revert_exceedsMaxYears() public {
        // Register for 11 years
        _commitAndRegister(alice, TEST_ID, 11, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        // Renew 2 more years: ~11y remaining + 2y > 12y cap
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(2), ID));
        vm.prank(alice);
        vm.expectRevert(Config.InvalidYears.selector);
        registrar.renew{value: 3 ether}(renewInput);
    }

    function test_renew_revert_invalidYears() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(0), ID));
        vm.prank(alice);
        vm.expectRevert(Config.InvalidYears.selector);
        registrar.renew{value: 1 ether}(renewInput);
    }

    function test_renew_revert_insufficientPayment() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(alice);
        vm.expectRevert(Config.InsufficientPayment.selector);
        registrar.renew{value: 1}(renewInput);
    }

    function test_renew_revert_tooManyYears() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(13), ID));
        vm.prank(alice);
        vm.expectRevert(Config.InvalidYears.selector);
        registrar.renew{value: 1 ether}(renewInput);
    }

    function test_burn_zeroTreasury_skipsTransfer() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(deployer);
        registrar.withdraw();
        assertEq(address(registrar).balance, 0);
        uint256 before = bob.balance;
        vm.prank(bob);
        registrar.burn(ID);
        assertEq(bob.balance, before);
        assertEq(registry.ownerOfId(ID), address(0));
    }

    function test_burn_lowTimestamp_fallbackExpiry() public {
        vm.warp(2000);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        registrar.commit(registrar.makeCommitment(ID, TEST_SECRET, alice));
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        registrar.registerTo{value: 1 ether}(_makeInput(1, ID, TEST_SECRET), alice);
        uint256 tokenId = _tokenId(ID);
        vm.prank(alice);
        registrar.burn(ID);
        assertEq(registry.expiry(tokenId), 1, "epoch-adjacent burn uses fallback expiry");
    }

    function test_balanceSlots_reclaimAfterUnsolicitedReserves() public {
        // Bob receives reserves he did not ask for. Lapsed records retain his balance
        // until the holder rejects them or someone re-registers those exact IDs.
        bytes4[3] memory ids = [bytes4(0x00020003), bytes4(0x00020004), bytes4(0x00030004)];
        address sender = carol;
        vm.deal(sender, 10 ether);
        // Track time in a local: via_ir hoists `block.timestamp` out of loops.
        uint256 t = block.timestamp;
        for (uint256 i; i < 3; ++i) {
            bytes4 ID = LibProquint.normalize(ids[i]);
            vm.prank(sender);
            registrar.commit(registrar.makeCommitment(ID, TEST_SECRET, bob));
            t += MIN_COMMITMENT_AGE + 1;
            vm.warp(t);
            vm.prank(sender);
            registrar.registerTo{value: 1 ether}(_makeInput(1, ID, TEST_SECRET), bob);
        }
        assertEq(registry.balanceOf(bob), 3);

        t += uint256(REGISTRATION_PERIOD) + uint256(GRACE_PERIOD) + uint256(PREMIUM_PERIOD) + 1;
        vm.warp(t);

        assertEq(registry.balanceOf(bob), 3, "lapse does not burn a token");
        for (uint256 i; i < 3; ++i) {
            bytes4 ID = LibProquint.normalize(ids[i]);
            vm.prank(sender);
            registrar.commit(registrar.makeCommitment(ID, TEST_SECRET, sender));
            t += MIN_COMMITMENT_AGE + 1;
            vm.warp(t);
            vm.prank(sender);
            registrar.registerTo{value: 1 ether}(_makeInput(1, ID, TEST_SECRET), sender);
        }
        assertEq(registry.balanceOf(bob), 0, "reclaim releases prior holder's slots");
        assertEq(registry.balanceOf(sender), 3);
        assertEq(registry.totalSupply(), 3);
    }
}
