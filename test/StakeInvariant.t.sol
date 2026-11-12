// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {StakeBaseTest, MockStETH} from "./StakeBase.sol";
import {Proquint} from "src/Proquint.sol";
import {Registrar} from "src/Registrar.sol";
import {StakeVault} from "src/stake/StakeVault.sol";
import {LibProquint} from "src/utils/LibProquint.sol";

/// @notice Drives the stake lifecycle with random deposits, draws, withdrawals, burns and warps.
contract StakeHandler is Test {
    Proquint public immutable proquint;
    StakeVault public immutable vault;
    MockStETH public immutable steth;
    address public immutable owner;

    uint256[] public ids;
    uint256 public ghostShares;

    constructor(Proquint proquint_, StakeVault vault_, MockStETH steth_, address owner_, uint256[] memory ids_) {
        proquint = proquint_;
        vault = vault_;
        steth = steth_;
        owner = owner_;
        for (uint256 i; i < ids_.length; ++i) {
            ids.push(ids_[i]);
        }
        _sync();
    }

    function idsLength() external view returns (uint256) {
        return ids.length;
    }

    function _pick(uint256 seed) internal view returns (uint256) {
        return ids[bound(seed, 0, ids.length - 1)];
    }

    function _sync() internal {
        uint256 sum;
        for (uint256 i; i < ids.length; ++i) {
            sum += vault.sharesOf(ids[i]);
        }
        ghostShares = sum;
    }

    function deposit(uint256 seed, uint256 amount) external {
        uint256 tokenId = _pick(seed);
        if (proquint.expiry(tokenId) <= block.timestamp) return;
        amount = bound(amount, 1, 0.05 ether);
        vm.prank(owner);
        try vault.deposit{value: amount}(bytes4(uint32(tokenId))) {} catch {}
        _sync();
    }

    function withdraw(uint256 seed, uint256 amount) external {
        uint256 tokenId = _pick(seed);
        uint256 value = vault.valueOf(bytes4(uint32(tokenId)));
        if (value == 0) return;
        amount = bound(amount, 1, value);
        vm.prank(owner);
        try vault.withdraw(bytes4(uint32(tokenId)), amount) {} catch {}
        _sync();
    }

    function renew(uint256 seed) external {
        uint256 tokenId = _pick(seed);
        uint64 exp = proquint.expiry(tokenId);
        if (exp == 0 || exp == type(uint64).max) return;
        if (block.timestamp > uint256(exp) + 300 days) return;
        uint256 remaining = exp > block.timestamp ? exp - block.timestamp : 0;
        uint256 floored = remaining / 365 days;
        if (floored + 1 > 12) return;
        uint256 price = ((uint256(1) << (floored + 1)) - (uint256(1) << floored)) * 0.000365 ether;

        bytes5 input = bytes5((uint40(uint8(1)) << 32) | uint40(uint32(tokenId)));
        vm.prank(owner);
        try proquint.renew{value: price}(input) {} catch {}
        _sync();
    }

    function burn(uint256 seed) external {
        uint256 tokenId = _pick(seed);
        if (proquint.expiry(tokenId) == 0) return;
        vm.prank(owner);
        try proquint.rejectReserve(bytes4(uint32(tokenId))) {} catch {}
        _sync();
    }

    function claim(uint256 seed) external {
        uint256 tokenId = _pick(seed);
        try vault.claim(bytes4(uint32(tokenId))) {} catch {}
        _sync();
    }

    function warp(uint256 delta) external {
        vm.warp(block.timestamp + bound(delta, 0, 400 days));
    }
}

contract StakeInvariantTest is StakeBaseTest {
    StakeHandler internal handler;
    uint256[] internal ids;

    function setUp() public override {
        super.setUp();
        vm.deal(address(this), 10 ether);

        ids.push(uint256(uint32(LibProquint.normalize(bytes4(0x00010002)))));
        ids.push(uint256(uint32(LibProquint.normalize(bytes4(0x00010003)))));
        ids.push(uint256(uint32(LibProquint.normalize(bytes4(0x00010004)))));

        vm.prank(bob);
        proquint.setAcceptsReserves(true);
        // Track time in a local: via_ir hoists `block.timestamp` reads out of loops.
        uint256 t = block.timestamp;
        for (uint256 i; i < ids.length; ++i) {
            bytes4 ID = bytes4(uint32(ids[i]));
            bytes32 input = bytes32(abi.encodePacked(uint8(1), ID, TEST_SECRET));
            bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, bob);
            registrar.commit{value: COMMIT_FEE}(commitment);
            t += MIN_COMMITMENT_AGE + 1;
            vm.warp(t);
            registrar.registerReserve{value: PRICE_PER_YEAR}(input, bob);
        }

        // Seed each id with a small position so invariants are non-trivial from the start.
        for (uint256 i; i < ids.length; ++i) {
            vm.prank(bob);
            vault.deposit{value: 0.01 ether}(bytes4(uint32(ids[i])));
        }

        handler = new StakeHandler(proquint, vault, steth, bob, ids);
        vm.deal(address(handler), 100 ether);
        targetContract(address(handler));
    }

    /// @dev The vault's running total always equals the sum of per-id shares.
    function invariant_totalShares() public view {
        assertEq(vault.totalSharesHeld(), handler.ghostShares(), "totalSharesHeld == sum(sharesOf)");
    }

    /// @dev Every stETH share held by the vault is attributed to some id (no unaccounted backing).
    function invariant_vaultBalanceBacksPositions() public view {
        assertEq(steth.sharesOf(address(vault)), vault.totalSharesHeld(), "vault shares == attributed shares");
    }

    /// @dev A non-empty position always has an entitled party (no orphaned stake).
    function invariant_positionsAlwaysEntitled() public view {
        for (uint256 i; i < ids.length; ++i) {
            if (vault.sharesOf(ids[i]) != 0) {
                assertTrue(vault.entitledOf(bytes4(uint32(ids[i]))) != address(0), "entitled != 0");
            }
        }
    }
}
