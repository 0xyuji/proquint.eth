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
import {TokenURI} from "src/utils/TokenURI.sol";
import {LibProquint} from "src/utils/LibProquint.sol";

contract ViewsTest is ProquintBaseTest {
    // ── Views ───────────────────────────────────────────────────────

    function test_getNode() public view {
        assertEq(registry.getNode(TEST_ID), LibProquint.namehash4(TEST_ID));
    }

    function test_owner_byNodeAndId() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        assertEq(_ownerById(ID), alice);
        assertEq(_ownerByNode(registry.getNode(ID)), alice);
    }

    function test_nftIdIsNormalizedUint32_notNamehash() public {
        uint256 tokenId = _commitAndRegister(alice, bytes4(0x00020001), 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(bytes4(0x00020001));
        bytes32 node = registry.getNode(ID);
        assertEq(tokenId, uint256(uint32(ID)));
        assertEq(registry.ownerOf(tokenId), alice);
        assertEq(index.ownerOfNode(node), alice);
        assertGt(uint256(node), type(uint32).max);
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.ownerOf(uint256(node));
    }

    function test_erc721_outOfRangeTokenId_cannotAliasCanonicalId() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        uint256 high = tokenId | (uint256(1) << 32);
        assertTrue(high > type(uint32).max);
        assertEq(registry.expiry(high), 0);
        assertEq(registry.resolver(high), address(0));
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.ownerOf(high);
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.getApproved(high);
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.approve(bob, high);
        vm.expectRevert(Config.NotMinted.selector);
        registry.tokenURI(high);
        vm.prank(alice);
        vm.expectRevert(Config.NonexistentToken.selector);
        registry.transferFrom(alice, bob, high);
        // The canonical ID remains untouched.
        assertEq(registry.ownerOf(tokenId), alice);
    }

    function test_recordExists() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        assertTrue(registry.recordExists(TEST_ID));
        bytes4 other = LibProquint.normalize(bytes4(0x00030004));
        assertFalse(registry.recordExists(other));
    }

    function test_phase_and_available_lifecycle() public {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        assertEq(uint8(registry.phase(ID)), uint8(Registry.Phase.Free));
        assertTrue(registry.available(ID));

        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        uint64 exp = registry.expiry(ID);
        assertEq(uint8(registry.phase(ID)), uint8(Registry.Phase.Active));
        assertFalse(registry.available(ID));

        vm.warp(uint256(exp)); // exactly at expiry -> grace
        assertEq(uint8(registry.phase(ID)), uint8(Registry.Phase.Grace));

        vm.warp(uint256(exp) + GRACE_PERIOD); // boundary is still grace
        assertEq(uint8(registry.phase(ID)), uint8(Registry.Phase.Grace));
        assertFalse(registry.available(ID));

        vm.warp(uint256(exp) + GRACE_PERIOD + 1); // premium
        assertEq(uint8(registry.phase(ID)), uint8(Registry.Phase.Premium));
        assertFalse(registry.available(ID));

        vm.warp(uint256(exp) + GRACE_PERIOD + PREMIUM_PERIOD); // premium end -> free
        assertEq(uint8(registry.phase(ID)), uint8(Registry.Phase.Free));
        assertTrue(registry.available(ID));
    }

    function test_phase_reservedTombstones() public {
        assertEq(uint8(registry.phase(bytes4(0))), uint8(Registry.Phase.Reserved));
        assertEq(uint8(registry.phase(bytes4(0xffffffff))), uint8(Registry.Phase.Reserved));
        assertFalse(registry.available(bytes4(0)));
        assertFalse(registry.available(bytes4(0xffffffff)));
    }

    function testFuzz_phase_agreesWithViews(uint256 warp) public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        vm.warp(bound(warp, 0, uint256(exp) + GRACE_PERIOD + PREMIUM_PERIOD + 1 days));

        Registry.Phase p = registry.phase(ID);
        bool live = _ownerById(ID) != address(0);
        bool avail = registry.available(ID);

        if (p == Registry.Phase.Active) {
            assertTrue(live);
            assertFalse(avail);
        } else if (p == Registry.Phase.Grace || p == Registry.Phase.Premium) {
            assertFalse(live);
            assertFalse(avail);
        } else if (p == Registry.Phase.Free) {
            assertFalse(live);
            assertTrue(avail);
        } else {
            fail(); // a real id never reads Reserved
        }
    }

    function test_resolver_defaultAndCustom() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 node = registry.getNode(ID);
        assertEq(_resolverById(ID), address(resolver));
        assertEq(_resolverByNode(node), address(resolver));

        vm.prank(alice);
        registry.setResolverForId(ID, address(0xBEEF));
        assertEq(_resolverById(ID), address(0xBEEF));
        assertEq(_resolverByNode(node), address(0xBEEF));
    }

    function test_setResolver_revert_notOwner() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        vm.prank(bob);
        vm.expectRevert(Config.Unauthorized.selector);
        registry.setResolverForId(LibProquint.normalize(TEST_ID), address(0xBEEF));
    }

    function test_setResolver_revert_expired() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.warp(block.timestamp + uint256(REGISTRATION_PERIOD) + 1);
        vm.prank(alice);
        vm.expectRevert(Config.Expired.selector);
        registry.setResolverForId(ID, address(0xBEEF));
    }

    function test_tokenURI() public {
        uint256 tokenId = _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        string memory uri = registry.tokenURI(tokenId);
        assertGt(bytes(uri).length, 0);
        // Metadata is a JSON data URI (the image inside it is the SVG).
        bytes memory prefix = bytes("data:application/json,");
        bytes memory uriBytes = bytes(uri);
        for (uint256 i; i < prefix.length; ++i) {
            assertEq(uriBytes[i], prefix[i]);
        }
    }

    function test_tokenURI_revert_notMinted() public {
        vm.expectRevert(Config.NotMinted.selector);
        registry.tokenURI(_tokenId(TEST_ID));
    }

    // ── Premium ─────────────────────────────────────────────────────

    function test_registerPremium() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);
        vm.warp(exp + GRACE_PERIOD + 1); // start of premium

        bytes27 secret = bytes27(uint216(77));
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, bob);
        vm.prank(bob);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        uint256 aliceBefore = alice.balance;
        uint256 registrarBefore = address(registrar).balance;
        vm.prank(bob);
        registrar.registerPremium{value: 80 ether}(input);
        assertEq(registry.ownerOf(_tokenId(ID)), bob);
        assertEq(registry.primaryOf(bob), ID);
        // The reclaim moves the slot: alice's balance is released, supply is unchanged.
        assertEq(registry.balanceOf(alice), 0);
        assertEq(registry.balanceOf(bob), 1);
        assertEq(registry.totalSupply(), 1);
        // No premium split: the full payment accrues to the registrar
        assertEq(alice.balance, aliceBefore, "previous owner receives nothing");
        assertGt(address(registrar).balance, registrarBefore, "registrar keeps the premium");
    }

    function test_registerPremium_revert_stillActive() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);

        bytes27 secret = bytes27(uint216(77));
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, bob);
        vm.prank(bob);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.prank(bob);
        vm.expectRevert(Config.NameNotAvailable.selector);
        registrar.registerPremium{value: 70 ether}(input);
    }

    function test_registerPremium_revert_inGrace_notYetPremium() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);

        // Expired but still in grace — premium window hasn't started
        vm.warp(exp + 1 days);

        bytes27 secret = bytes27(uint216(77));
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, bob);
        vm.prank(bob);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.prank(bob);
        vm.expectRevert(Config.NotInPremiumPeriod.selector);
        registrar.registerPremium{value: 70 ether}(input);
    }

    function test_registerPremium_revert_atGraceBoundary() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);

        bytes27 secret = bytes27(uint216(77));
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, bob);
        // Commit just before the boundary so the reveal lands exactly on `expiry + GRACE`.
        vm.warp(uint256(exp) + GRACE_PERIOD - MIN_COMMITMENT_AGE - 1);
        vm.prank(bob);
        registrar.commit(commitment);
        vm.warp(uint256(exp) + GRACE_PERIOD);

        // The premium window is half-open — at the exact boundary the name is still in grace.
        vm.prank(bob);
        vm.expectRevert(Config.NotInPremiumPeriod.selector);
        registrar.registerPremium{value: 80 ether}(input);
    }

    function test_registerPremium_revert_afterPremium() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint64 exp = registry.expiry(ID);

        // Past grace + premium the name reads as available (expiry == 0) — the premium path no
        // longer applies; a plain `register` is the correct call.
        vm.warp(exp + GRACE_PERIOD + PREMIUM_PERIOD + 1);
        assertEq(registry.expiry(ID), 0);

        bytes27 secret = bytes27(uint216(77));
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, bob);
        vm.prank(bob);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);

        vm.prank(bob);
        vm.expectRevert(Config.NotInPremiumPeriod.selector);
        registrar.registerPremium{value: 70 ether}(input);
    }

    /// @dev Premium registration is self-only by signature: there is no recipient argument,
    ///      so the caller always becomes the owner and primary.
    function test_registerPremium_callerBecomesPrimary() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        uint256 t = uint256(registry.expiry(ID)) + GRACE_PERIOD + 1; // start of premium
        vm.warp(t);

        bytes27 secret = bytes27(uint216(77));
        bytes32 input = _makeInput(1, ID, secret);
        bytes32 commitment = registrar.makeCommitment(ID, secret, carol);
        vm.prank(carol);
        registrar.commit(commitment);
        t += MIN_COMMITMENT_AGE + 1;
        vm.warp(t);

        vm.prank(carol);
        registrar.registerPremium{value: 80 ether}(input);
        assertEq(registry.ownerOf(_tokenId(ID)), carol);
        assertEq(registry.primaryOf(carol), ID);
        assertEq(registry.primaryOf(bob), bytes4(0));
    }

    // ── Registrar admin ─────────────────────────────────────────────

    function test_withdraw() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        uint256 collected = address(registrar).balance;
        assertGt(collected, 0, "commit + registration fees accrued");
        uint256 deployerBefore = deployer.balance;
        vm.prank(deployer);
        registrar.withdraw();
        assertEq(address(registrar).balance, 0);
        assertEq(deployer.balance, deployerBefore + collected, "owner receives the fees");
    }

    function test_withdraw_revert_notOwner() public {
        vm.prank(alice);
        vm.expectRevert(Config.Unauthorized.selector);
        registrar.withdraw();
    }

    function test_setDefaultResolver_revert_zeroAddress() public {
        vm.prank(deployer);
        vm.expectRevert(Config.ZeroAddress.selector);
        registry.setDefaultResolver(address(0));
    }

    function test_setDefaultResolver_revert_notControlOwner() public {
        vm.prank(alice);
        vm.expectRevert(Config.Unauthorized.selector);
        registry.setDefaultResolver(alice);
    }

    function test_setTokenURI() public {
        TokenURI gen = new TokenURI();
        vm.prank(deployer);
        registry.setTokenURI(address(gen));
        assertEq(address(registry.tokenURIGenerator()), address(gen));
    }

    function test_setTokenURI_revert_notControlOwner() public {
        TokenURI newGen = new TokenURI();
        vm.prank(alice);
        vm.expectRevert(Config.Unauthorized.selector);
        registry.setTokenURI(address(newGen));
    }

    function test_setTokenURI_revert_zeroAddress() public {
        vm.prank(deployer);
        vm.expectRevert(Config.ZeroAddress.selector);
        registry.setTokenURI(address(0));
    }

    function test_resolver_clearedOnBurn_andReregister() public {
        // A custom resolver must not survive a burn: otherwise the next registrant inherits the
        // previous owner's resolution pointer (and any records behind it).
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        assertEq(_resolverById(ID), address(resolver), "default at registration");
        vm.prank(alice);
        registry.setResolverForId(ID, address(0xBEEF));
        assertEq(_resolverById(ID), address(0xBEEF));

        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registrar.burn(ID);
        assertEq(registry.resolverOfId(ID), address(0), "burned record has no resolver");

        vm.warp(uint256(registry.expiry(uint256(uint32(ID)))) + registrar.PREMIUM_END() + 1);
        _commitAndRegister(bob, TEST_ID, 1, TEST_SECRET);
        assertEq(_resolverById(ID), address(resolver), "re-registration falls back to default");
    }

    function test_resolver_clearedOnReclaim() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(alice);
        registry.setResolverForId(ID, address(0xBEEF));

        vm.warp(block.timestamp + uint256(REGISTRATION_PERIOD) + uint256(GRACE_PERIOD) + uint256(PREMIUM_PERIOD) + 1);
        _commitAndRegister(bob, TEST_ID, 1, TEST_SECRET);
        assertEq(_resolverById(ID), address(resolver), "reclaim resets to the live default");
    }

    function test_resolver_reclaimFollowsCurrentDefault() public {
        _commitAndRegister(alice, TEST_ID, 1, TEST_SECRET);
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(alice);
        registry.setResolverForId(ID, address(0xBEEF));

        // Admin rotates the default while the name is live.
        vm.prank(deployer);
        registry.setDefaultResolver(address(0xCAFE));

        vm.warp(block.timestamp + uint256(REGISTRATION_PERIOD) + uint256(GRACE_PERIOD) + uint256(PREMIUM_PERIOD) + 1);
        _commitAndRegister(bob, TEST_ID, 1, TEST_SECRET);
        assertEq(_resolverById(ID), address(0xCAFE), "reclaim follows the live default");
    }
}
