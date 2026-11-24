// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {ProquintBaseTest, ERC721Acceptor, ERC721Rejector, BatchTransferCaller, BatchRegistrarCaller} from "./ProquintBase.sol";
import {Config} from "src/Config.sol";
import {Registry} from "src/Registry.sol";
import {Registrar} from "src/Registrar.sol";
import {Proquint} from "src/Proquint.sol";
import {LibProquint} from "src/utils/LibProquint.sol";

contract RevertedCommitBatch {
    function retry(Registry core, bytes32 rejected, bytes32 accepted, uint256 fee) external payable {
        try Registrar(address(core)).commit(rejected) {
            revert("first commit unexpectedly succeeded");
        } catch {}
        Registrar(address(core)).commit{value: fee}(accepted);
    }

    function twoDeployments(Registry first, Registry second, bytes32 commitment, uint256 fee) external payable {
        Registrar(address(first)).commit{value: fee}(commitment);
        Registrar(address(second)).commit{value: fee}(commitment);
    }
}

contract RefundReentry {
    Registrar immutable core;
    uint256 immutable fee;
    bytes32 immutable second;
    bool public blocked;

    constructor(Registrar core_, uint256 fee_, bytes32 second_) {
        core = core_;
        fee = fee_;
        second = second_;
    }

    function run(bytes32 first) external payable {
        core.commit{value: msg.value}(first);
    }

    receive() external payable {
        try core.commit{value: fee}(second) {
            revert("guard bypassed");
        } catch (bytes memory reason) {
            blocked = bytes4(reason) == Config.BatchedCallDisallowed.selector;
        }
    }
}

contract RegistrationTest is ProquintBaseTest {
    // ── Reserved IDs ────────────────────────────────────────────────

    function test_reservedIds() public view {
        // NULL_ID is an unowned tombstone: reads as blank, never a token
        assertEq(_ownerById(bytes4(0)), address(0));
        assertEq(registry.expiry(bytes4(0)), type(uint64).max);

        // CONTROL_ID is a reserved tombstone (not a token)
        assertEq(_ownerById(bytes4(0xffffffff)), address(0));
        assertEq(registry.expiry(bytes4(0xffffffff)), type(uint64).max);

        // Admin is a plain address outside the ERC-721 namespace.
        assertEq(registry.owner(), deployer);
        assertEq(registry.totalSupply(), 0);
    }

    function test_reservedIds_cannotRenew() public {
        // Tombstones have no owner, so they fail the NotMinted gate before pricing runs.
        bytes5 controlInput = bytes5(abi.encodePacked(uint8(1), bytes4(0xffffffff)));
        vm.prank(alice);
        vm.expectRevert(Config.NotMinted.selector);
        registrar.renew{value: 1 ether}(controlInput);

        bytes5 nullInput = bytes5(abi.encodePacked(uint8(1), bytes4(0)));
        vm.prank(alice);
        vm.expectRevert(Config.NotMinted.selector);
        registrar.renew{value: 1 ether}(nullInput);
    }

    /// @dev The gas-golfed full-slot writes rely on `Token.owner` at byte 0 and
    ///      `Token.expiry` at byte 20. Pin the compiler-visible layout used by those writes.
    function test_tokenStorageLayout_ownerThenExpiry() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        uint64 exp = registry.expiry(tokenId);
        // `_token` is the first Config slot; mapping entries are keccak256(key || slot).
        bytes32 raw = vm.load(address(registry), keccak256(abi.encode(tokenId, uint256(0))));
        bytes32 expected = bytes32(uint256(uint160(alice)) | (uint256(exp) << 160));
        assertEq(raw, expected);
    }

    function test_noBatching_revertedAttemptDoesNotConsumeGuard() public {
        RevertedCommitBatch caller = new RevertedCommitBatch();
        bytes32 accepted = keccak256("accepted");
        caller.retry{value: COMMIT_FEE}(registry, keccak256("rejected"), accepted, COMMIT_FEE);
        assertEq(registrar.commitments(accepted), block.timestamp);
    }

    function test_noBatching_isPerDeployment() public {
        RevertedCommitBatch caller = new RevertedCommitBatch();
        Registry second = Registry(address(new Proquint(deployer)));
        bytes32 commitment = keccak256("independent");
        caller.twoDeployments{value: 2 * COMMIT_FEE}(registry, second, commitment, COMMIT_FEE);
        assertEq(registrar.commitments(commitment), block.timestamp);
        assertEq(Registrar(address(second)).commitments(commitment), block.timestamp);
    }

    function test_noBatching_blocksRefundReentry() public {
        bytes32 first = keccak256("first");
        bytes32 second = keccak256("second");
        RefundReentry caller = new RefundReentry(registrar, COMMIT_FEE, second);
        vm.deal(address(caller), COMMIT_FEE);
        caller.run{value: COMMIT_FEE + 1}(first);
        assertTrue(caller.blocked());
        assertEq(registrar.commitments(first), block.timestamp);
        assertEq(registrar.commitments(second), 0);
    }

    // ── Admin ───────────────────────────────────────────────────────

    function test_transferOwnership() public {
        vm.prank(deployer);
        registry.transferOwnership(alice);
        vm.prank(alice);
        registry.setDefaultResolver(bob);
        assertEq(registry.defaultResolver(), bob);
        assertEq(registry.owner(), alice);
    }

    function test_transferOwnership_revert_notControlOwner() public {
        vm.prank(alice);
        vm.expectRevert(Config.Unauthorized.selector);
        registry.transferOwnership(alice);
    }

    function test_transferOwnership_revert_zeroAddress() public {
        vm.prank(deployer);
        vm.expectRevert(Config.ZeroAddress.selector);
        registry.transferOwnership(address(0));
    }

    function test_name() public view {
        assertEq(registry.name(), "Proquint Name System");
    }

    function test_symbol() public view {
        assertEq(registry.symbol(), "PROQUINT");
    }

    function test_supportsInterface() public view {
        assertTrue(registry.supportsInterface(0x01ffc9a7));
        assertTrue(registry.supportsInterface(0x80ac58cd));
        assertTrue(registry.supportsInterface(0x5b5e139f));
        assertFalse(registry.supportsInterface(0xdeadbeef));
    }

    // ── Commit ──────────────────────────────────────────────────────

    function test_makeCommitment_deterministic() public view {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        assertEq(registrar.makeCommitment(ID, TEST_SECRET, alice), registrar.makeCommitment(ID, TEST_SECRET, alice));
    }

    function test_commit() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        assertTrue(registrar.commitments(commitment) != 0);
    }

    function test_commit_revert_insufficientFee() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        vm.expectRevert(Config.InsufficientCommitFee.selector);
        registrar.commit(commitment);
    }

    function test_commit_fee_nonRefundable() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        uint256 balBefore = alice.balance;
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        assertEq(alice.balance, balBefore - COMMIT_FEE);
    }

    function test_makeCommitment_different_recipients() public view {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 c1 = registrar.makeCommitment(ID, TEST_SECRET, alice);
        bytes32 c2 = registrar.makeCommitment(ID, TEST_SECRET, bob);
        assertTrue(c1 != c2);
    }

    function test_makeCommitment_bindsContractAndChain() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 expected = keccak256(abi.encodePacked(ID, TEST_SECRET, alice, address(registrar), block.chainid));
        assertEq(registrar.makeCommitment(ID, TEST_SECRET, alice), expected);

        bytes32 before = registrar.makeCommitment(ID, TEST_SECRET, alice);
        bytes32 node = registry.getNode(ID);
        uint256 tokenId = _tokenId(ID);
        vm.chainId(999);
        assertTrue(registrar.makeCommitment(ID, TEST_SECRET, alice) != before, "chain id is bound");
        assertEq(registry.getNode(ID), node, "node is not chain-domain-separated");
        assertEq(_tokenId(ID), tokenId, "token ID is not chain-domain-separated");
    }

    function test_commit_revert_duplicate_fresh() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        // Immediate re-commit should fail (not expired yet)
        vm.prank(alice);
        vm.expectRevert(Config.CommitmentExists.selector);
        registrar.commit{value: COMMIT_FEE}(commitment);
    }

    function test_commit_allows_reuse_after_expiry() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MAX_COMMITMENT_AGE + 1);
        // Should succeed now
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
    }

    function test_commit_revert_batchedCommit() public {
        // Two commits bundled in one tx — the tstore guard reverts the second call.
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 c1 = registrar.makeCommitment(ID, TEST_SECRET, alice);
        bytes32 c2 = registrar.makeCommitment(LibProquint.normalize(bytes4(0x00030004)), TEST_SECRET, alice);
        BatchRegistrarCaller batcher = new BatchRegistrarCaller();
        vm.prank(alice);
        vm.expectRevert(Config.BatchedCallDisallowed.selector);
        batcher.commitTwo{value: 2 * COMMIT_FEE}(registrar, c1, c2);
    }

    function test_register_revert_batchedCommitReveal() public {
        // commit + register in one tx — the guard reverts `register` before the reveal checks,
        // so a bundled call can never skip the commit-reveal delay.
        bytes4 ID = LibProquint.normalize(TEST_ID);
        BatchRegistrarCaller batcher = new BatchRegistrarCaller();
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, address(batcher));
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        uint256 price = _estimateFee(1, ID);
        vm.prank(alice);
        vm.expectRevert(Config.BatchedCallDisallowed.selector);
        batcher.commitAndRegister{value: COMMIT_FEE + price}(registrar, commitment, input, price);
    }

    function test_register_revert_batchedPrecommittedReveals() public {
        // Even aged, independent commitments cannot be revealed in one transaction.
        bytes4 ID2 = LibProquint.normalize(bytes4(0x00030004));
        bytes27 secret2 = bytes27(uint216(77));
        address batcher = address(new BatchRegistrarCaller());
        vm.deal(batcher, 10 ether);
        bytes32 c1 = registrar.makeCommitment(LibProquint.normalize(TEST_ID), TEST_SECRET, batcher);
        bytes32 c2 = registrar.makeCommitment(ID2, secret2, batcher);
        vm.prank(batcher);
        registrar.commit{value: COMMIT_FEE}(c1);
        vm.prank(batcher);
        registrar.commit{value: COMMIT_FEE}(c2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.expectRevert(Config.BatchedCallDisallowed.selector);
        BatchRegistrarCaller(batcher).registerReserveTwo(
            registrar,
            _makeInput(1, LibProquint.normalize(TEST_ID), TEST_SECRET),
            _makeInput(1, ID2, secret2),
            _estimateFee(1, LibProquint.normalize(TEST_ID)),
            _estimateFee(1, ID2),
            batcher
        );
        assertEq(registry.ownerOfId(LibProquint.normalize(TEST_ID)), address(0));
        assertEq(registry.ownerOfId(ID2), address(0));
        assertEq(registry.balanceOf(batcher), 0);
    }

    // ── Register (primary) ──────────────────────────────────────────

    function test_register() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.ownerOf(tokenId), alice);
        assertEq(registry.balanceOf(alice), 1);
        assertEq(registry.totalSupply(), 1);
        assertEq(registry.primaryOf(alice), tokenId);
    }

    function test_register_afterGraceAndPremium_sameOwner() public {
        uint256 firstToken = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);

        // During grace/premium the record is still non-zero and owned.
        vm.warp(exp + GRACE_PERIOD + 1);
        assertEq(registry.expiry(ID), exp, "raw deadline during grace/premium");
        assertEq(registry.ownerOf(firstToken), alice);

        // Past grace + premium the record reads as 0 and is available again. The stale primary must
        // not block the original owner from re-registering.
        vm.warp(exp + GRACE_PERIOD + PREMIUM_PERIOD + 1);
        assertEq(registry.expiry(ID), 0, "available reads as 0");

        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.ownerOf(_tokenId(ID)), alice);
        assertEq(registry.balanceOf(alice), 1, "old token burned, new one minted");
        assertEq(registry.primaryOf(alice), _tokenId(ID));
    }

    function test_register_afterGraceAndPremium_newOwner() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(registry.expiry(ID) + GRACE_PERIOD + PREMIUM_PERIOD + 1);

        _commitAndRegister(bob, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
        assertEq(registry.balanceOf(alice), 0, "expired token burned on re-registration");
        assertEq(registry.primaryOf(alice), 0, "old owner's primary pointer cleared");
        assertEq(registry.primaryOf(bob), _tokenId(ID));
    }

    function test_register_revert_alreadyHasPrimary() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID2 = LibProquint.normalize(bytes4(0x00030004));
        bytes27 secret2 = bytes27(uint216(99));
        bytes32 input2 = _makeInput(1, ID2, secret2);
        bytes32 commitment2 = registrar.makeCommitment(ID2, secret2, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.HasPrimary.selector);
        registrar.register{value: 1 ether}(input2);
    }

    function test_register_deadPrimary_autoCleared() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID2 = LibProquint.normalize(bytes4(0x00030004));
        // Let TEST_ID die completely (past grace + premium) — the pointer is dead weight
        vm.warp(registry.expiry(TEST_ID) + uint256(GRACE_PERIOD) + uint256(PREMIUM_PERIOD) + 1);
        // Registering a different id auto-clears the dead pointer instead of reverting HasPrimary
        _commitAndRegister(alice, ID2, 1, bytes27(uint216(77)));
        assertEq(registry.primaryOf(alice), _tokenId(ID2));
    }

    function test_register_revert_premiumPrimary() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID2 = LibProquint.normalize(bytes4(0x00030004));
        // In premium the name is still the owner's — the pointer is not dead yet
        vm.warp(registry.expiry(TEST_ID) + GRACE_PERIOD + 1);
        bytes27 secret2 = bytes27(uint216(99));
        bytes32 input2 = _makeInput(1, ID2, secret2);
        bytes32 commitment2 = registrar.makeCommitment(ID2, secret2, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.HasPrimary.selector);
        registrar.register{value: 1 ether}(input2);
    }

    function test_register_revert_nullId() public {
        bytes32 input = _makeInput(1, bytes4(0), TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(bytes4(0), TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.NameNotAvailable.selector);
        registrar.register{value: 1 ether}(input);
    }

    function test_register_revert_insufficientFee() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.InsufficientPayment.selector);
        registrar.register{value: 0}(input);
    }

    function test_register_revert_invalidYears_zero() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(0, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.InvalidYears.selector);
        registrar.register{value: 1 ether}(input);
    }

    function test_register_revert_tooNew() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        // Don't wait — try immediately
        vm.prank(alice);
        vm.expectRevert(Config.CommitmentTooNew.selector);
        registrar.register{value: 1 ether}(input);
    }

    function test_register_revert_tooOld() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MAX_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.CommitmentTooOld.selector);
        registrar.register{value: 1 ether}(input);
    }

    function test_register_refunds_excess() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        uint256 fee = _estimateFee(1, ID);
        uint256 balBefore = alice.balance;
        vm.prank(alice);
        registrar.register{value: 10 ether}(input);
        assertEq(alice.balance, balBefore - fee, "should refund excess");
    }

    // ── RegisterReserve ─────────────────────────────────────────────

    function test_registerReserve() public {
        _registerToReserve(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
        assertEq(registry.balanceOf(bob), 1);
        assertEq(registry.primaryOf(bob), 0);
    }

    function test_registerReserve_revert_zeroAddress() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, address(0));
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Config.ZeroAddress.selector);
        registrar.registerReserve{value: 1 ether}(input, address(0));
    }

    /// @dev An unsolicited mint to an address that has not opted in must revert, so a balance
    ///      cannot be filled with junk to exhaust `MAX_IDS`.
    function test_registerReserve_revert_unsolicited() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, bob);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        assertFalse(registry.acceptsReserves(bob));
        vm.prank(alice);
        vm.expectRevert(Config.UnsolicitedReserve.selector);
        registrar.registerReserve{value: 1 ether}(input, bob);
    }

    /// @dev Minting a reserve to yourself never needs consent.
    function test_registerReserve_toSelf_noConsent() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        assertFalse(registry.acceptsReserves(alice));
        vm.prank(alice);
        registrar.registerReserve{value: 1 ether}(input, alice);
        assertEq(registry.ownerOf(_tokenId(ID)), alice);
        assertEq(registry.primaryOf(alice), 0);
    }

    function test_setAcceptsReserves_toggles() public {
        assertFalse(registry.acceptsReserves(bob));
        vm.prank(bob);
        registry.setAcceptsReserves(true);
        assertTrue(registry.acceptsReserves(bob));
        vm.prank(bob);
        registry.setAcceptsReserves(false);
        assertFalse(registry.acceptsReserves(bob));
    }

    function test_register_hasPrimary_doesNotConsumeCommitment() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID2 = LibProquint.normalize(bytes4(0x00030004));
        bytes27 secret2 = bytes27(uint216(99));
        bytes32 input2 = _makeInput(1, ID2, secret2);
        bytes32 commitment2 = registrar.makeCommitment(ID2, secret2, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.prank(alice);
        vm.expectRevert(Config.HasPrimary.selector);
        registrar.register{value: 1 ether}(input2);

        // The commitment survives the doomed reveal: clearing the primary lets it succeed.
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registrar.register{value: 1 ether}(input2);
        assertEq(registry.ownerOfId(ID2), alice);
    }
}
