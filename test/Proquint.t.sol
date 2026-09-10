// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Registry} from "src/Registry.sol";
import {Inbox721} from "src/Inbox721.sol";
import {Registrar} from "src/Registrar.sol";
import {UniversalResolver} from "src/Resolver.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {TokenURI} from "src/utils/TokenURI.sol";
import {IERC721Receiver} from "src/IProquint.sol";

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

/// @dev Disambiguates the overloaded setResolver(bytes4,...) from setResolver(bytes32,...).
interface IRegistryById {
    function setResolver(bytes4 id, address newResolver) external;
}

contract BatchTransferCaller {
    function transferTwo(Registry registry, address from, address to, uint256 first, uint256 second) external {
        registry.transferFrom(from, to, first);
        registry.transferFrom(from, to, second);
    }
}

contract ProquintTest is Test {
    Registry public registry;
    Registrar public registrar;
    UniversalResolver public resolver;

    address public deployer = makeAddr("deployer");
    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");
    address public carol = makeAddr("carol");

    // Test proquint: 0x00010002 (already normalized: 0x0001 < 0x0002)
    bytes4 constant TEST_ID = bytes4(0x00010002);
    bytes27 constant TEST_SECRET = bytes27(uint216(42));
    bytes4 constant CONTROL_ID = bytes4(0xffffffff);

    // ── Constants mirrored from Registrar/Inbox721 ──
    uint256 constant MIN_COMMITMENT_AGE = 25 seconds;
    uint256 constant MAX_COMMITMENT_AGE = 25 minutes;
    uint256 constant PRICE_PER_YEAR = 0.00024 ether;
    uint256 constant PRICE_PER_MONTH = 0.00002 ether;
    uint256 constant TWIN_MULTIPLIER = 5;
    uint64 constant GRACE_PERIOD = 300 days;
    uint64 constant PREMIUM_PERIOD = 65 days;
    uint64 constant ANYONE_PERIOD = 7 days;
    uint64 constant TRANSFER_PENALTY = 7 days;
    uint256 constant REGISTRATION_PERIOD = 365 days;
    uint256 constant MONTH_DURATION = REGISTRATION_PERIOD / 12;

    function setUp() public {
        // Warp to a realistic timestamp so block.timestamp > registration periods
        vm.warp(1_700_000_000);
        registry = new Registry(deployer);
        registrar = new Registrar(deployer, address(registry));
        resolver = new UniversalResolver(address(registry));
        vm.startPrank(deployer);
        registry.setRegistrar(address(registrar));
        registry.setDefaultResolver(address(resolver));
        vm.stopPrank();
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        vm.deal(carol, 100 ether);
    }

    // ── Helpers ─────────────────────────────────────────────────────

    /// @dev Build commit-reveal input: bytes1(yrs) ++ bytes4(id) ++ bytes27(secret)
    function _makeInput(uint8 yrs, bytes4 id, bytes27 secret) internal pure returns (bytes32) {
        return bytes32(abi.encodePacked(yrs, id, secret));
    }

    /// @dev Full commit-reveal-register flow (primary), returns tokenId.
    function _commitAndRegister(address user, bytes4 id, uint8 yrs, bytes27 secret) internal returns (uint256 tokenId) {
        bytes4 ID = LibProquint.normalize(id);
        bytes32 input = _makeInput(yrs, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, user);

        vm.prank(user);
        registrar.commit(commitment);

        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        uint256 fee = _estimateFee(yrs, ID);
        vm.prank(user);
        registrar.register{value: fee + 0.1 ether}(input);
        tokenId = uint256(uint32(ID));
    }

    /// @dev Commit-reveal-register into `receiver`'s inbox, paid by `sender`.
    function _registerToInbox(address sender, address receiver, bytes4 id, bytes27 secret) internal {
        bytes4 ID = LibProquint.normalize(id);
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, receiver);
        vm.prank(sender);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        uint256 fee = _estimateFee(1, ID);
        vm.prank(sender);
        registrar.registerInbox{value: fee + 0.1 ether}(input, receiver);
    }

    function _estimateFee(uint8 yrs, bytes4 id) internal pure returns (uint256) {
        uint256 fee = ((uint256(1) << yrs) - 1) * PRICE_PER_YEAR;
        if (LibProquint.isTwin(id)) fee *= TWIN_MULTIPLIER;
        return fee;
    }

    /// @dev Call owner(bytes32) explicitly to avoid overload ambiguity.
    function _ownerByNode(bytes32 node) internal view returns (address) {
        (bool ok, bytes memory ret) = address(registry).staticcall(abi.encodeWithSignature("owner(bytes32)", node));
        require(ok);
        return abi.decode(ret, (address));
    }

    /// @dev Call owner(bytes4) explicitly to avoid overload ambiguity.
    function _ownerById(bytes4 id) internal view returns (address) {
        (bool ok, bytes memory ret) = address(registry).staticcall(abi.encodeWithSignature("owner(bytes4)", id));
        require(ok);
        return abi.decode(ret, (address));
    }

    /// @dev Call resolver(bytes32) explicitly to avoid overload ambiguity.
    function _resolverByNode(bytes32 node) internal view returns (address) {
        (bool ok, bytes memory ret) = address(registry).staticcall(abi.encodeWithSignature("resolver(bytes32)", node));
        require(ok);
        return abi.decode(ret, (address));
    }

    /// @dev Call resolver(bytes4) explicitly to avoid overload ambiguity.
    function _resolverById(bytes4 id) internal view returns (address) {
        (bool ok, bytes memory ret) = address(registry).staticcall(abi.encodeWithSignature("resolver(bytes4)", id));
        require(ok);
        return abi.decode(ret, (address));
    }

    // ════════════════════════════════════════════════════════════════
    //  Deployment / Control Ownership
    // ════════════════════════════════════════════════════════════════

    function test_reservedIds() public {
        // NULL_ID is an unowned tombstone: reads as blank, never registerable
        assertEq(_ownerById(bytes4(0)), address(0));
        assertEq(registry.expiry(bytes4(0)), type(uint64).max);
        vm.expectRevert(Inbox721.NotMinted.selector);
        registry.ownerOf(0);

        // CONTROL_ID is the admin NFT held by the control owner
        assertEq(registry.ownerOf(uint256(uint32(CONTROL_ID))), deployer);
        assertEq(registry.totalSupply(), 1);
    }

    function test_reservedIds_cannotRenew() public {
        // Max-expiry reserved records must revert cleanly, not panic on uint64 overflow.
        bytes5 controlInput = bytes5(abi.encodePacked(uint8(1), CONTROL_ID));
        vm.prank(alice);
        vm.expectRevert(Registrar.NameNotAvailable.selector);
        registrar.renew{value: 1 ether}(controlInput);

        bytes5 nullInput = bytes5(abi.encodePacked(uint8(1), bytes4(0)));
        vm.prank(alice);
        vm.expectRevert(Registrar.NameNotAvailable.selector);
        registrar.renew{value: 1 ether}(nullInput);
    }

    function test_transferOwnership() public {
        vm.prank(deployer);
        registry.transferOwnership(alice);
        // New control owner can update registrar
        vm.prank(alice);
        registry.setRegistrar(bob);
        assertEq(registry.registrar(), bob);
    }

    function test_transferOwnership_revert_notControlOwner() public {
        vm.prank(alice);
        vm.expectRevert(Inbox721.Unauthorized.selector);
        registry.transferOwnership(bob);
    }

    function test_transferOwnership_revert_zeroAddress() public {
        vm.prank(deployer);
        vm.expectRevert(Inbox721.ZeroAddress.selector);
        registry.transferOwnership(address(0));
    }

    // ════════════════════════════════════════════════════════════════
    //  ERC721 Metadata
    // ════════════════════════════════════════════════════════════════

    function test_name() public view {
        assertEq(registry.name(), "Proquint Name System");
    }

    function test_symbol() public view {
        assertEq(registry.symbol(), "PROQUINT");
    }

    function test_supportsInterface() public view {
        assertTrue(registry.supportsInterface(0x01ffc9a7)); // ERC165
        assertTrue(registry.supportsInterface(0x80ac58cd)); // ERC721
        assertTrue(registry.supportsInterface(0x5b5e139f)); // ERC721Metadata
        assertFalse(registry.supportsInterface(0xdeadbeef));
    }

    // ════════════════════════════════════════════════════════════════
    //  Commit-Reveal
    // ════════════════════════════════════════════════════════════════

    function test_makeCommitment_deterministic() public view {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 c1 = registrar.makeCommitment(ID, TEST_SECRET, alice);
        bytes32 c2 = registrar.makeCommitment(ID, TEST_SECRET, alice);
        assertEq(c1, c2);
        assertTrue(c1 != bytes32(0));
    }

    function test_makeCommitment_different_recipients() public view {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 c1 = registrar.makeCommitment(ID, TEST_SECRET, alice);
        bytes32 c2 = registrar.makeCommitment(ID, TEST_SECRET, bob);
        assertTrue(c1 != c2);
    }

    function test_commit() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        assertTrue(registrar.commitments(commitment) != 0);
    }

    function test_commit_revert_duplicate_fresh() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        // Immediate re-commit should fail (not expired yet)
        vm.prank(alice);
        vm.expectRevert(Registrar.CommitmentExists.selector);
        registrar.commit(commitment);
    }

    function test_commit_allows_reuse_after_expiry() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MAX_COMMITMENT_AGE + 1);
        // Should succeed now
        vm.prank(alice);
        registrar.commit(commitment);
    }

    // ════════════════════════════════════════════════════════════════
    //  Register (primary)
    // ════════════════════════════════════════════════════════════════

    function test_register() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.ownerOf(tokenId), alice);
        assertEq(registry.balanceOf(alice), 1);
        assertEq(registry.totalSupply(), 2); // control token + 1
        assertEq(registry.primaryName(alice), LibProquint.normalize(TEST_ID));
    }

    function test_register_revert_tooNew() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        // Don't wait — try immediately
        vm.prank(alice);
        vm.expectRevert(Registrar.CommitmentTooNew.selector);
        registrar.register{value: 1 ether}(input);
    }

    function test_register_revert_tooOld() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MAX_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Registrar.CommitmentTooOld.selector);
        registrar.register{value: 1 ether}(input);
    }

    function test_register_revert_insufficientFee() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Registrar.InsufficientPayment.selector);
        registrar.register{value: 0}(input);
    }

    function test_register_revert_alreadyHasPrimary() public {
        // Register first proquint
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        // Try to register another — alice already has a primary
        bytes4 ID2 = LibProquint.normalize(bytes4(0x00030004));
        bytes27 secret2 = bytes27(uint216(99));
        bytes32 input2 = _makeInput(1, ID2, secret2);
        bytes32 commitment2 = registrar.makeCommitment(ID2, secret2, alice);
        vm.prank(alice);
        registrar.commit(commitment2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Inbox721.HasPrimary.selector);
        registrar.register{value: 1 ether}(input2);
    }

    function test_register_revert_invalidYears_zero() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(0, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Registrar.InvalidYears.selector);
        registrar.register{value: 1 ether}(input);
    }

    function test_register_revert_nullId() public {
        bytes32 input = _makeInput(1, bytes4(0), TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(bytes4(0), TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Registrar.NameNotAvailable.selector);
        registrar.register{value: 1 ether}(input);
    }

    function test_register_reRegistration_afterFullExpiry() public {
        // Alice registers, let it fully expire (past grace + premium)
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        vm.warp(exp + GRACE_PERIOD + PREMIUM_PERIOD + 1);

        // Bob re-registers the same name
        bytes27 secret2 = bytes27(uint216(88));
        bytes32 input2 = _makeInput(1, ID, secret2);
        bytes32 commitment2 = registrar.makeCommitment(ID, secret2, bob);
        vm.prank(bob);
        registrar.commit(commitment2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        uint256 fee = _estimateFee(1, ID);
        vm.prank(bob);
        registrar.register{value: fee + 1 ether}(input2);

        assertEq(_ownerById(ID), bob);
        assertEq(registry.primaryName(bob), ID);
        assertEq(registry.primaryName(alice), bytes4(0), "old owner primary should be cleared");
    }

    function test_register_refunds_excess() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        uint256 fee = _estimateFee(1, ID);
        uint256 balBefore = alice.balance;
        vm.prank(alice);
        registrar.register{value: 10 ether}(input);
        assertEq(alice.balance, balBefore - fee, "should refund excess");
    }

    // ════════════════════════════════════════════════════════════════
    //  RegisterInbox
    // ════════════════════════════════════════════════════════════════

    function test_registerInbox() public {
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint256 tokenId = uint256(uint32(ID));

        assertEq(registry.ownerOf(tokenId), bob);
        assertTrue(registry.inboxExpiry(ID) != 0, "should be in inbox");
        assertEq(registry.inboxCount(bob), 1);
        assertEq(registry.totalInbox(), 1);
        // Primary should NOT be set yet (still in inbox)
        assertEq(registry.primaryName(bob), bytes4(0));
    }

    function test_registerInbox_revert_zeroAddress() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = _makeInput(1, ID, TEST_SECRET);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, address(0));
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        vm.expectRevert(Registrar.ZeroAddress.selector);
        registrar.registerInbox{value: 1 ether}(input, address(0));
    }

    function test_registerInbox_revert_inboxFull() public {
        // Fill bob's inbox to MAX_INBOX_COUNT (45).
        // NOTE: track time in a local instead of reading block.timestamp in the loop —
        // the via_ir optimizer hoists TIMESTAMP reads out of loops, freezing vm.warp targets.
        uint256 t = block.timestamp;
        for (uint256 i = 0; i < 45; i++) {
            // forge-lint: disable-next-line(unsafe-typecast)
            bytes4 ID = LibProquint.normalize(bytes4(uint32(0x00010002 + i * 0x00020002)));
            bytes27 secret = bytes27(uint216(1000 + i));
            bytes32 input = _makeInput(1, ID, secret);
            bytes32 commitment = registrar.makeCommitment(ID, secret, bob);
            vm.prank(alice);
            registrar.commit(commitment);
            unchecked {
                t += MIN_COMMITMENT_AGE + 1;
            }
            vm.warp(t);
            vm.prank(alice);
            registrar.registerInbox{value: 1 ether}(input, bob);
        }
        assertEq(registry.inboxCount(bob), 45);

        // 46th should revert
        bytes4 ID = LibProquint.normalize(bytes4(0x0fff0ffe));
        bytes32 input = _makeInput(1, ID, bytes27(uint216(9999)));
        bytes32 commitment = registrar.makeCommitment(ID, bytes27(uint216(9999)), bob);
        vm.prank(alice);
        registrar.commit(commitment);
        unchecked {
            t += MIN_COMMITMENT_AGE + 1;
        }
        vm.warp(t);
        vm.prank(alice);
        vm.expectRevert(Inbox721.InboxFull.selector);
        registrar.registerInbox{value: 1 ether}(input, bob);
    }

    // ════════════════════════════════════════════════════════════════
    //  Inbox: claim / reject / clean
    // ════════════════════════════════════════════════════════════════

    function test_claimInbox() public {
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        vm.prank(bob);
        registry.claimInbox(ID);

        assertEq(registry.inboxExpiry(ID), 0, "inbox should be cleared");
        assertEq(registry.inboxCount(bob), 0);
        assertEq(registry.totalInbox(), 0);
        assertEq(registry.primaryName(bob), ID, "primary should be set");
    }

    function test_claimInbox_revert_alreadyHasPrimary() public {
        // Give bob a primary first
        _commitAndRegister(bob, bytes4(0x00050006), 1, bytes27(uint216(55)));
        assertTrue(registry.primaryName(bob) != bytes4(0));

        // Now send TEST_ID to bob's inbox
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        // Bob can't claim — already has primary
        vm.prank(bob);
        vm.expectRevert(Inbox721.HasPrimary.selector);
        registry.claimInbox(ID);
    }

    function test_claimInbox_revert_notReceiver() public {
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        vm.prank(carol);
        vm.expectRevert(Inbox721.NotReceiver.selector);
        registry.claimInbox(ID);
    }

    function test_claimInbox_revert_pastInboxExpiry() public {
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 ie = registry.inboxExpiry(ID);

        vm.warp(ie + 1);
        vm.prank(bob);
        vm.expectRevert(Inbox721.InboxExpired.selector);
        registry.claimInbox(ID);
    }

    function test_claimInbox_revert_notInInbox() public {
        vm.prank(alice);
        vm.expectRevert(Inbox721.InboxExpired.selector);
        registry.claimInbox(TEST_ID);
    }

    function test_claimInboxAsPrimary_swap() public {
        // Bob has a primary
        uint256 primaryTokenId = _commitAndRegister(bob, bytes4(0x00050006), 1, bytes27(uint216(55)));
        bytes4 primaryId = LibProquint.normalize(bytes4(0x00050006));
        assertEq(registry.primaryName(bob), primaryId);

        // Send TEST_ID to bob's inbox
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        uint64 primaryExpiryBefore = registry.expiry(primaryId);
        uint8 inboxCountBefore = registry.inboxCount(bob);

        // Swap: inbox name becomes primary, old primary goes to inbox with penalty
        vm.prank(bob);
        registry.claimInboxAsPrimary(ID);

        assertEq(registry.primaryName(bob), ID, "inbox name should be primary");
        assertEq(registry.inboxExpiry(ID), 0, "new primary should not be in inbox");
        assertTrue(registry.inboxExpiry(primaryId) != 0, "old primary should be in inbox");
        assertEq(registry.expiry(primaryId), primaryExpiryBefore - TRANSFER_PENALTY, "penalty not applied");
        assertEq(registry.inboxCount(bob), inboxCountBefore, "inbox count should be unchanged by swap");
        assertEq(registry.ownerOf(primaryTokenId), bob);
    }

    function test_claimInboxAsPrimary_revert_noPrimary() public {
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        // Bob has an inbox item but no primary to swap with
        vm.prank(bob);
        vm.expectRevert(Inbox721.NotPrimary.selector);
        registry.claimInboxAsPrimary(ID);
    }

    function test_rejectInbox() public {
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        uint256 balBefore = bob.balance;
        vm.prank(bob);
        registrar.rejectInbox(ID);

        assertEq(registry.inboxExpiry(ID), 0);
        assertEq(registry.inboxCount(bob), 0);
        // Token should be burned
        vm.expectRevert(Inbox721.NotMinted.selector);
        registry.ownerOf(uint256(uint32(ID)));
        // Bob should have received a refund (12 whole months remaining)
        assertEq(bob.balance - balBefore, 12 * PRICE_PER_MONTH, "refund mismatch");
    }

    function test_rejectInbox_revert_notReceiver() public {
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        vm.prank(carol);
        vm.expectRevert(Inbox721.NotOwner.selector);
        registrar.rejectInbox(ID);
    }

    function test_rejectInbox_revert_afterInboxExpiry() public {
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 ie = registry.inboxExpiry(ID);

        vm.warp(ie + 1);
        vm.prank(bob);
        vm.expectRevert(Inbox721.InboxExpired.selector);
        registrar.rejectInbox(ID);
    }

    function test_rejectInbox_revert_notInInbox() public {
        vm.prank(alice);
        vm.expectRevert(Inbox721.NotMinted.selector);
        registrar.rejectInbox(TEST_ID);
    }

    function test_cleanInbox() public {
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 ie = registry.inboxExpiry(ID);

        vm.warp(ie + ANYONE_PERIOD + 1);

        vm.prank(carol);
        registrar.cleanInbox(ID);

        assertEq(registry.inboxExpiry(ID), 0);
        vm.expectRevert(Inbox721.NotMinted.selector);
        registry.ownerOf(uint256(uint32(ID)));
    }

    function test_cleanInbox_revert_tooEarly() public {
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        vm.prank(carol);
        vm.expectRevert(Registrar.InboxNotExpired.selector);
        registrar.cleanInbox(ID);
    }

    function test_cleanInbox_expiredName_cleanerReward() public {
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);

        // Warp past name expiry — zero refund, cleaner still gets the base reward
        vm.warp(exp + 1 days);

        uint256 carolBefore = carol.balance;
        vm.prank(carol);
        registrar.cleanInbox(ID);

        assertEq(carol.balance - carolBefore, PRICE_PER_MONTH, "cleaner reward mismatch");
    }

    function test_cleanInbox_largeRefund_split() public {
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 ie = registry.inboxExpiry(ID);

        // Clean as soon as cleanable: ~10 whole months of refund remain
        vm.warp(ie + ANYONE_PERIOD + 1);

        uint256 bobBefore = bob.balance;
        uint256 carolBefore = carol.balance;
        vm.prank(carol);
        registrar.cleanInbox(ID);

        // Refund > 2x cleaner reward → 50/50 split
        uint256 bobGain = bob.balance - bobBefore;
        uint256 carolGain = carol.balance - carolBefore;
        assertGt(bobGain, 2 * PRICE_PER_MONTH);
        assertEq(bobGain, carolGain, "refund should be split 50/50");
    }

    function test_cleanInbox_smallRefund_cleanerOnly() public {
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);

        // Warp to ~1 month before name expiry: refund <= 2x cleaner reward
        vm.warp(exp - MONTH_DURATION - 1 days);

        uint256 bobBefore = bob.balance;
        uint256 carolBefore = carol.balance;
        vm.prank(carol);
        registrar.cleanInbox(ID);

        assertEq(bob.balance, bobBefore, "receiver gets nothing on small refund");
        assertEq(carol.balance - carolBefore, PRICE_PER_MONTH, "cleaner gets base reward");
    }

    // ════════════════════════════════════════════════════════════════
    //  Shelve (primary → inbox)
    // ════════════════════════════════════════════════════════════════

    function test_moveToInbox() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        assertEq(registry.primaryName(alice), ID);

        uint64 expiryBefore = registry.expiry(ID);

        vm.prank(alice);
        registry.moveToInbox(ID);

        assertEq(registry.primaryName(alice), bytes4(0), "primary should be cleared");
        assertTrue(registry.inboxExpiry(ID) != 0, "should be in inbox");
        assertEq(registry.inboxCount(alice), 1);
        assertEq(registry.totalInbox(), 1);
        assertEq(registry.expiry(ID), expiryBefore - TRANSFER_PENALTY, "exact penalty mismatch");
        assertEq(registry.ownerOf(uint256(uint32(ID))), alice);
    }

    function test_moveToInbox_revert_notOwner() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        vm.prank(bob);
        vm.expectRevert(Inbox721.NotOwner.selector);
        registry.moveToInbox(ID);
    }

    function test_moveToInbox_revert_alreadyInInbox() public {
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        vm.prank(bob);
        vm.expectRevert(Inbox721.AlreadyInInbox.selector);
        registry.moveToInbox(ID);
    }

    function test_moveToInbox_revert_expired() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        uint64 exp = registry.expiry(ID);
        vm.warp(exp + 1);

        vm.prank(alice);
        vm.expectRevert(Inbox721.Expired.selector);
        registry.moveToInbox(ID);
    }

    function test_moveToInbox_then_claimInbox() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        // Shelve
        vm.prank(alice);
        registry.moveToInbox(ID);
        assertEq(registry.primaryName(alice), bytes4(0));

        // Re-claim
        vm.prank(alice);
        registry.claimInbox(ID);
        assertEq(registry.primaryName(alice), ID, "primary should be restored");
        assertEq(registry.inboxExpiry(ID), 0);
        assertEq(registry.inboxCount(alice), 0);
    }

    // ════════════════════════════════════════════════════════════════
    //  ERC721 Transfers
    // ════════════════════════════════════════════════════════════════

    function test_transferFrom() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 expiryBefore = registry.expiry(ID);

        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId);

        assertEq(registry.ownerOf(tokenId), bob);
        assertEq(registry.balanceOf(alice), 0);
        assertEq(registry.balanceOf(bob), 1);
        assertTrue(registry.inboxExpiry(ID) != 0, "should land in inbox after transfer");
        assertEq(registry.expiry(ID), expiryBefore - TRANSFER_PENALTY, "penalty not applied");
        assertEq(registry.primaryName(alice), bytes4(0), "sender primary should be cleared");
    }

    function test_transferFrom_revert_toZero() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        vm.expectRevert(Inbox721.ZeroAddress.selector);
        registry.transferFrom(alice, address(0), tokenId);
    }

    function test_transferFrom_canBeBatched() public {
        uint256 first = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.moveToInbox(TEST_ID);

        bytes4 secondId = bytes4(0x00030004);
        uint256 second = _commitAndRegister(alice, secondId, 1, bytes27(uint216(43)));
        BatchTransferCaller batcher = new BatchTransferCaller();

        vm.prank(alice);
        registry.setApprovalForAll(address(batcher), true);
        batcher.transferTwo(registry, alice, bob, first, second);

        assertEq(registry.ownerOf(first), bob);
        assertEq(registry.ownerOf(second), bob);
        assertEq(registry.inboxCount(bob), 2);
    }

    function test_transferFrom_revert_notApproved() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(bob);
        vm.expectRevert(Inbox721.Unauthorized.selector);
        registry.transferFrom(alice, bob, tokenId);
    }

    function test_transferFrom_approved() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.approve(bob, tokenId);
        assertEq(registry.getApproved(tokenId), bob);

        vm.prank(bob);
        registry.transferFrom(alice, carol, tokenId);
        assertEq(registry.ownerOf(tokenId), carol);
        assertEq(registry.getApproved(tokenId), address(0), "approval should be cleared");
    }

    function test_transferFrom_approvedForAll() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.setApprovalForAll(bob, true);
        assertTrue(registry.isApprovedForAll(alice, bob));

        vm.prank(bob);
        registry.transferFrom(alice, carol, tokenId);
        assertEq(registry.ownerOf(tokenId), carol);
    }

    function test_transferFrom_revert_expired() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        vm.warp(exp + 1);

        vm.prank(alice);
        vm.expectRevert(Inbox721.Expired.selector);
        registry.transferFrom(alice, bob, tokenId);
    }

    function test_transferFrom_inboxToInbox() public {
        // Register to bob's inbox
        _registerToInbox(alice, bob, TEST_ID, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint256 tokenId = uint256(uint32(ID));

        uint8 bobInboxBefore = registry.inboxCount(bob);
        uint256 totalInboxBefore = registry.totalInbox();

        // Bob can transfer while in inbox → goes to carol's inbox
        vm.prank(bob);
        registry.transferFrom(bob, carol, tokenId);

        assertEq(registry.ownerOf(tokenId), carol);
        assertEq(registry.inboxCount(bob), bobInboxBefore - 1);
        assertEq(registry.inboxCount(carol), 1);
        assertEq(registry.totalInbox(), totalInboxBefore, "inbox-to-inbox doesn't change total");
        assertTrue(registry.inboxExpiry(ID) > 0);
    }

    function test_transferFrom_controlToken_movesAdmin() public {
        // CONTROL_ID is a normal NFT — transferring it transfers admin control
        vm.prank(deployer);
        registry.transferFrom(deployer, alice, uint256(uint32(CONTROL_ID)));

        vm.prank(alice);
        registry.setDefaultResolver(bob);
        assertEq(registry.defaultResolver(), bob);
    }

    function test_transferFrom_controlToken_notInbox() public {
        // CONTROL_ID transfers directly: it must not enter the inbox state machine.
        vm.prank(deployer);
        registry.transferFrom(deployer, alice, uint256(uint32(CONTROL_ID)));

        assertEq(registry.inboxExpiry(CONTROL_ID), 0);
        assertEq(registry.inboxCount(alice), 0);
        assertEq(registry.totalInbox(), 0);
    }

    function test_controlToken_cannotBeBurned() public {
        vm.prank(deployer);
        registry.transferFrom(deployer, alice, uint256(uint32(CONTROL_ID)));

        vm.prank(alice);
        vm.expectRevert(Inbox721.NotInInbox.selector);
        registrar.rejectInbox(CONTROL_ID);

        vm.prank(alice);
        vm.expectRevert(Registrar.InboxNotExpired.selector);
        registrar.cleanInbox(CONTROL_ID);
    }

    function test_safeTransferFrom_toEOA() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.safeTransferFrom(alice, bob, tokenId);
        assertEq(registry.ownerOf(tokenId), bob);
    }

    function test_safeTransferFrom_toContract() public {
        ERC721Acceptor acceptor = new ERC721Acceptor();
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        registry.safeTransferFrom(alice, address(acceptor), tokenId);
        assertEq(registry.ownerOf(tokenId), address(acceptor));
    }

    function test_safeTransferFrom_revert_unsafeRecipient() public {
        ERC721Rejector rejector = new ERC721Rejector();
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(alice);
        vm.expectRevert(Inbox721.UnsafeRecipient.selector);
        registry.safeTransferFrom(alice, address(rejector), tokenId);
    }

    // ════════════════════════════════════════════════════════════════
    //  Renew
    // ════════════════════════════════════════════════════════════════

    function test_renew() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 oldExpiry = registry.expiry(ID);

        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(alice);
        registrar.renew{value: 1 ether}(renewInput);

        uint64 newExpiry = registry.expiry(ID);
        assertEq(newExpiry, oldExpiry + uint64(REGISTRATION_PERIOD));
    }

    function test_renew_anyoneCanPay() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 oldExpiry = registry.expiry(ID);

        // Bob pays for alice's renewal — owner unchanged
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(bob);
        registrar.renew{value: 1 ether}(renewInput);

        assertEq(registry.expiry(ID), oldExpiry + uint64(REGISTRATION_PERIOD));
        assertEq(_ownerById(ID), alice);
    }

    function test_renew_revert_notMinted() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(alice);
        vm.expectRevert(Registrar.NameNotAvailable.selector);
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

        // Base resets to now when already expired
        assertEq(registry.expiry(ID), uint64(block.timestamp) + uint64(REGISTRATION_PERIOD));
    }

    function test_renew_revert_pastGrace() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        vm.warp(exp + GRACE_PERIOD + 1);

        bytes5 renewInput = bytes5(abi.encodePacked(uint8(1), ID));
        vm.prank(alice);
        vm.expectRevert(Registrar.NameNotAvailable.selector);
        registrar.renew{value: 1 ether}(renewInput);
    }

    function test_renew_revert_exceedsMaxYears() public {
        // Register for 11 years
        _commitAndRegister(alice, TEST_ID, 11, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        // Renew 2 more years: floor(~11yr) + 2 = 12 → not < MAX_YEARS
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(2), ID));
        vm.prank(alice);
        vm.expectRevert(Registrar.InvalidYears.selector);
        registrar.renew{value: 3 ether}(renewInput);
    }

    function test_renew_revert_invalidYears() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes5 renewInput = bytes5(abi.encodePacked(uint8(0), ID));
        vm.prank(alice);
        vm.expectRevert(Registrar.InvalidYears.selector);
        registrar.renew{value: 1 ether}(renewInput);
    }

    // ════════════════════════════════════════════════════════════════
    //  Registry Lookups
    // ════════════════════════════════════════════════════════════════

    function test_getNode() public view {
        bytes32 node = registry.getNode(TEST_ID);
        assertEq(node, LibProquint.namehash4(LibProquint.normalize(TEST_ID)));
        assertTrue(node != bytes32(0));
    }

    function test_owner_byNodeAndId() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 node = registry.getNode(TEST_ID);

        assertEq(_ownerByNode(node), alice);
        assertEq(_ownerById(ID), alice);

        // After expiry → zero
        uint64 exp = registry.expiry(ID);
        vm.warp(exp + 1);
        assertEq(_ownerByNode(node), address(0));
        assertEq(_ownerById(ID), address(0));
    }

    function test_recordExists() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        assertTrue(registry.recordExists(ID));
        assertFalse(registry.recordExists(bytes4(0x0abc0abd)));

        uint64 exp = registry.expiry(ID);
        vm.warp(exp + 1);
        assertFalse(registry.recordExists(ID));
    }

    function test_resolver_defaultAndCustom() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 node = registry.getNode(TEST_ID);

        // Default resolver
        assertEq(_resolverById(ID), address(resolver));
        assertEq(_resolverByNode(node), address(resolver));

        // Owner sets custom resolver
        address custom = makeAddr("customResolver");
        vm.prank(alice);
        IRegistryById(address(registry)).setResolver(ID, custom);
        assertEq(_resolverById(ID), custom);
        assertEq(_resolverByNode(node), custom);
    }

    function test_setResolver_revert_notOwner() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        vm.prank(bob);
        vm.expectRevert(Inbox721.Unauthorized.selector);
        IRegistryById(address(registry)).setResolver(ID, bob);
    }

    function test_primaryName() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.primaryName(alice), LibProquint.normalize(TEST_ID));
        assertEq(registry.primaryName(bob), bytes4(0));
    }

    // ════════════════════════════════════════════════════════════════
    //  TokenURI
    // ════════════════════════════════════════════════════════════════

    function test_tokenURI() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        string memory uri = registry.tokenURI(tokenId);
        assertTrue(bytes(uri).length > 0);
        // Check it starts with the expected prefix
        bytes memory prefix = bytes("data:application/json,");
        bytes memory uriBytes = bytes(uri);
        for (uint256 i = 0; i < prefix.length; i++) {
            assertEq(uriBytes[i], prefix[i]);
        }
    }

    function test_tokenURI_revert_notMinted() public {
        vm.expectRevert(Inbox721.NotMinted.selector);
        registry.tokenURI(999);
    }

    // ════════════════════════════════════════════════════════════════
    //  Premium Registration
    // ════════════════════════════════════════════════════════════════

    function test_registerPremium() public {
        // First register, let it expire into premium period
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);

        vm.warp(exp + GRACE_PERIOD + 1 days);

        // Bob registers during premium
        bytes27 secret2 = bytes27(uint216(77));
        bytes32 input2 = _makeInput(1, ID, secret2);
        bytes32 commitment2 = registrar.makeCommitment(ID, secret2, bob);
        vm.prank(bob);
        registrar.commit(commitment2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        uint256 aliceBefore = alice.balance;
        vm.prank(bob);
        registrar.registerPremium{value: 70 ether}(input2, bob);

        assertEq(_ownerById(ID), bob);
        assertEq(registry.primaryName(bob), ID);
        // Decaying premium is split 50% to the previous owner
        assertGt(alice.balance, aliceBefore, "previous owner should receive premium share");
        assertEq(registry.primaryName(alice), bytes4(0), "old primary should be cleared");
    }

    function test_registerPremium_revert_stillActive() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        bytes27 secret2 = bytes27(uint216(77));
        bytes32 input2 = _makeInput(1, ID, secret2);
        bytes32 commitment2 = registrar.makeCommitment(ID, secret2, bob);
        vm.prank(bob);
        registrar.commit(commitment2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.prank(bob);
        vm.expectRevert(Registrar.NameNotAvailable.selector);
        registrar.registerPremium{value: 70 ether}(input2, bob);
    }

    function test_registerPremium_revert_inGrace_notYetPremium() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);

        // Expired but still in grace — premium window hasn't started
        vm.warp(exp + 1 days);

        bytes27 secret2 = bytes27(uint216(77));
        bytes32 input2 = _makeInput(1, ID, secret2);
        bytes32 commitment2 = registrar.makeCommitment(ID, secret2, bob);
        vm.prank(bob);
        registrar.commit(commitment2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.prank(bob);
        vm.expectRevert(Registrar.NotInPremiumPeriod.selector);
        registrar.registerPremium{value: 70 ether}(input2, bob);
    }

    function test_registerPremium_revert_afterPremium() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);

        vm.warp(exp + GRACE_PERIOD + PREMIUM_PERIOD + 1);

        bytes27 secret2 = bytes27(uint216(77));
        bytes32 input2 = _makeInput(1, ID, secret2);
        bytes32 commitment2 = registrar.makeCommitment(ID, secret2, bob);
        vm.prank(bob);
        registrar.commit(commitment2);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.prank(bob);
        vm.expectRevert(Registrar.NotInPremiumPeriod.selector);
        registrar.registerPremium{value: 70 ether}(input2, bob);
    }

    // ════════════════════════════════════════════════════════════════
    //  Fees / Withdraw
    // ════════════════════════════════════════════════════════════════

    function test_withdraw() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        uint256 contractBal = address(registrar).balance;
        assertTrue(contractBal > 0);

        uint256 deployerBal = deployer.balance;
        vm.prank(deployer);
        registrar.withdraw();
        assertEq(deployer.balance, deployerBal + contractBal);
        assertEq(address(registrar).balance, 0);
    }

    function test_withdraw_revert_notOwner() public {
        vm.prank(alice);
        vm.expectRevert(Registrar.Unauthorized.selector);
        registrar.withdraw();
    }

    // ════════════════════════════════════════════════════════════════
    //  Admin
    // ════════════════════════════════════════════════════════════════

    function test_setRegistrar() public {
        vm.prank(deployer);
        registry.setRegistrar(alice);
        assertEq(registry.registrar(), alice);
    }

    function test_setRegistrar_revert_notControlOwner() public {
        vm.prank(alice);
        vm.expectRevert(Inbox721.Unauthorized.selector);
        registry.setRegistrar(alice);
    }

    function test_setRegistrar_revert_zeroAddress() public {
        vm.prank(deployer);
        vm.expectRevert(Inbox721.ZeroAddress.selector);
        registry.setRegistrar(address(0));
    }

    function test_setDefaultResolver_revert_notControlOwner() public {
        vm.prank(alice);
        vm.expectRevert(Inbox721.Unauthorized.selector);
        registry.setDefaultResolver(alice);
    }

    function test_setTokenURI() public {
        TokenURI newGen = new TokenURI();
        vm.prank(deployer);
        registry.setTokenURI(address(newGen));
        assertEq(address(registry.tokenURIGenerator()), address(newGen));
    }

    function test_setTokenURI_revert_notControlOwner() public {
        TokenURI newGen = new TokenURI();
        vm.prank(alice);
        vm.expectRevert(Inbox721.Unauthorized.selector);
        registry.setTokenURI(address(newGen));
    }

    function test_setTokenURI_revert_zeroAddress() public {
        vm.prank(deployer);
        vm.expectRevert(Inbox721.ZeroAddress.selector);
        registry.setTokenURI(address(0));
    }

    // ════════════════════════════════════════════════════════════════
    //  ERC721 view edge cases
    // ════════════════════════════════════════════════════════════════

    function test_balanceOf() public {
        assertEq(registry.balanceOf(alice), 0);

        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertEq(registry.balanceOf(alice), 1);

        _registerToInbox(bob, alice, bytes4(0x00030004), bytes27(uint216(43)));
        assertEq(registry.balanceOf(alice), 2);
    }

    function test_balanceOf_zeroAddress() public view {
        assertEq(registry.balanceOf(address(0)), 0);
    }

    function test_ownerOf_revert_notMinted() public {
        vm.expectRevert(Inbox721.NotMinted.selector);
        registry.ownerOf(999);
    }

    function test_getApproved_revert_notMinted() public {
        vm.expectRevert(Inbox721.NotMinted.selector);
        registry.getApproved(999);
    }

    function test_approve_revert_unauthorized() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(bob);
        vm.expectRevert(Inbox721.Unauthorized.selector);
        registry.approve(carol, tokenId);
    }

    function test_approve_controlToken() public {
        // CONTROL_ID follows normal ERC-721 approval rules like any other token
        vm.prank(deployer);
        registry.approve(alice, uint256(uint32(CONTROL_ID)));
        assertEq(registry.getApproved(uint256(uint32(CONTROL_ID))), alice);
    }

    function test_isApprovedForAll() public {
        assertFalse(registry.isApprovedForAll(alice, bob));

        vm.prank(alice);
        registry.setApprovalForAll(bob, true);
        assertTrue(registry.isApprovedForAll(alice, bob));

        vm.prank(alice);
        registry.setApprovalForAll(bob, false);
        assertFalse(registry.isApprovedForAll(alice, bob));
    }
}
