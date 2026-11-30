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

    function commitWithRefund(bytes32 commitment) external payable {
        core.commit{value: msg.value}(commitment);
    }

    receive() external payable {
        core.rejectReserve(id);
        burned = true;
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

    function test_rejectReserve() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint256 balBefore = bob.balance;
        vm.prank(bob);
        registrar.rejectReserve(ID);

        assertEq(registry.balanceOf(bob), 0);
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.ownerOf(_tokenId(ID));
        assertEq(bob.balance, balBefore, "no refund");
    }

    function test_rejectReserve_thenReregister_keepsNodeIndex() public {
        // `_idsByNode` is written only on the fresh-mint branch; a burn leaves it set, so a
        // later re-registration (also fresh) must still resolve the node to the new owner.
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 node = LibProquint.namehash4(ID);
        vm.prank(bob);
        registrar.rejectReserve(ID);
        assertEq(_ownerByNode(node), address(0), "burned record is not live");

        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertEq(_ownerByNode(node), alice, "node resolves after re-register");
        assertEq(registry.getNode(ID), node);
        assertEq(registry.ownerOf(tokenId), alice);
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

    function test_rejectReserve_revert_primaryLocked() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(alice);
        vm.expectRevert(Config.PrimaryLocked.selector);
        registrar.rejectReserve(ID);
        assertEq(registry.ownerOf(tokenId), alice);
    }

    function test_rejectReserve_revert_inGrace() public {
        // Burning mid-lifecycle would skip the premium window and allow base-price re-registration.
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + 1);
        vm.prank(bob);
        vm.expectRevert(Config.Expired.selector);
        registrar.rejectReserve(ID);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
    }

    function test_rejectReserve_revert_inPremium() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + 1);
        vm.prank(bob);
        vm.expectRevert(Config.Expired.selector);
        registrar.rejectReserve(ID);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
    }

    function test_rejectReserve_whenFree_stillWorks() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + PREMIUM_PERIOD + 1);
        vm.prank(bob);
        registrar.rejectReserve(ID);
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.ownerOf(_tokenId(ID));
    }

    // ── Clean reserve (permissionless, fully-free only) ─────────────

    /// @dev Anyone may burn a fully-free reserve, releasing the holder's balance slot.
    function test_cleanReserve() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + PREMIUM_PERIOD + 1);

        vm.prank(carol);
        registrar.cleanReserve(ID);
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.ownerOf(_tokenId(ID));
        assertEq(registry.balanceOf(bob), 0);
        assertEq(registry.totalSupply(), 0);
    }

    /// @dev The freed name is re-registrable immediately.
    function test_cleanReserve_thenReregister() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + PREMIUM_PERIOD + 1);
        vm.prank(carol);
        registrar.cleanReserve(ID);

        _commitAndRegister(carol, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.ownerOf(_tokenId(ID)), carol);
    }

    function test_cleanReserve_revert_active() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(carol);
        vm.expectRevert(Config.Expired.selector);
        registrar.cleanReserve(ID);
    }

    function test_cleanReserve_revert_inGrace() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + 1);
        vm.prank(carol);
        vm.expectRevert(Config.Expired.selector);
        registrar.cleanReserve(ID);
    }

    function test_cleanReserve_revert_primaryLocked() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + PREMIUM_PERIOD + 1);
        vm.prank(carol);
        vm.expectRevert(Config.PrimaryLocked.selector);
        registrar.cleanReserve(ID);
        assertEq(registry.ownerOf(tokenId), alice);
    }

    function test_cleanReserve_revert_notMinted() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(carol);
        vm.expectRevert(Config.NotMinted.selector);
        registrar.cleanReserve(ID);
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
        assertEq(logs.length, 2);
        assertEq(logs[0].topics[0], keccak256("Renewed(bytes4,uint64)"));
        assertEq(logs[1].topics[0], keccak256("Transfer(address,address,uint256)"));
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.ownerOf(tokenId);
    }

    function test_commit_refundBurn_emitsCommitBeforeBurn() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 id = LibProquint.normalize(TEST_ID);
        RenewRefundBurnProbe payer = new RenewRefundBurnProbe(registrar, id);
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.transferFrom(alice, address(payer), tokenId);

        vm.deal(address(this), 1 ether);
        vm.recordLogs();
        payer.commitWithRefund{value: 1 ether}(keccak256("new commitment"));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertTrue(payer.burned());
        assertEq(logs.length, 2);
        assertEq(logs[0].topics[0], keccak256("Committed(bytes32,address)"));
        assertEq(logs[1].topics[0], keccak256("Transfer(address,address,uint256)"));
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
        uint256 quote = registrar.renewPriceWei(1, REGISTRATION_PERIOD, false);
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
        uint256 quote = registrar.renewPriceWei(1, REGISTRATION_PERIOD - 1, false);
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
        uint256 firstPrice = registrar.renewPriceWei(1, firstRemaining, LibProquint.isTwin(first));
        uint256 secondPrice = registrar.renewPriceWei(1, secondRemaining, LibProquint.isTwin(second));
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

    function test_balanceSlots_selfHealAfterUnsolicitedReserves() public {
        // Bob receives reserves he did not ask for (a sender pays the transfer fee); once they are
        // fully free, anyone can clean them and Bob's MAX_IDS slot is usable again.
        bytes4[3] memory ids = [bytes4(0x00020003), bytes4(0x00020004), bytes4(0x00030004)];
        address sender = carol;
        vm.deal(sender, 10 ether);
        _acceptReserves(bob);
        // Track time in a local: via_ir hoists `block.timestamp` out of loops.
        uint256 t = block.timestamp;
        for (uint256 i; i < 3; ++i) {
            bytes4 ID = LibProquint.normalize(ids[i]);
            vm.prank(sender);
            registrar.commit{value: COMMIT_FEE}(registrar.makeCommitment(ID, TEST_SECRET, bob));
            t += MIN_COMMITMENT_AGE + 1;
            vm.warp(t);
            vm.prank(sender);
            registrar.registerReserve{value: 1 ether}(_makeInput(1, ID, TEST_SECRET), bob);
        }
        assertEq(registry.balanceOf(bob), 3);

        t += uint256(REGISTRATION_PERIOD) + uint256(GRACE_PERIOD) + uint256(PREMIUM_PERIOD) + 1;
        vm.warp(t);

        for (uint256 i; i < 3; ++i) {
            registrar.cleanReserve(LibProquint.normalize(ids[i])); // permissionless
        }
        assertEq(registry.balanceOf(bob), 0, "balance slots recovered");

        // A freed slot can be re-registered normally.
        _commitAndRegister(bob, ids[0], 1, TEST_SECRET);
        assertEq(registry.ownerOfId(LibProquint.normalize(ids[0])), bob);
    }
}
