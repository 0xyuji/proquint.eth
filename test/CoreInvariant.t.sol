// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Proquint} from "src/Proquint.sol";
import {Registrar} from "src/Registrar.sol";
import {UniversalResolver} from "src/Resolver.sol";
import {NodeIndex} from "src/NodeIndex.sol";
import {LibProquint} from "src/utils/LibProquint.sol";

/// @notice Randomly drives the name lifecycle: commit/register, renew, transfer, primary changes,
///         burns and time warps. All actions are contained: a rejected action is a no-op.
contract CoreHandler is Test {
    Proquint public immutable p;
    address public immutable a;
    address public immutable b;
    address public immutable c;

    uint256[] public ids;
    mapping(uint256 => bool) public hasCommitment;

    uint256 public premiumReclaims; // ghost counter: proves the reclaim path lands

    bytes27 internal constant SECRET = bytes27(uint216(7));

    constructor(Proquint p_, address a_, address b_, address c_, uint256[] memory ids_) {
        p = p_;
        a = a_;
        b = b_;
        c = c_;
        for (uint256 i; i < ids_.length; ++i) {
            ids.push(ids_[i]);
        }
    }

    function _pick(uint256 seed) internal view returns (uint256) {
        return ids[bound(seed, 0, ids.length - 1)];
    }

    function commit(uint256 seed) external {
        uint256 id = _pick(seed);
        bytes4 ID = bytes4(uint32(id));
        bytes32 c = p.makeCommitment(ID, SECRET, a);
        try p.commit{value: 1e12}(c) {
            hasCommitment[id] = true;
        } catch {}
    }

    function registerReserve(uint256 seed, uint8 yrs) external {
        uint256 id = _pick(seed);
        if (!hasCommitment[id]) return;
        yrs = uint8(bound(yrs, 1, 12));
        bytes4 ID = bytes4(uint32(id));
        bytes32 input = bytes32(abi.encodePacked(yrs, ID, SECRET));
        try p.registerReserve{value: 1 ether}(input, a) {
            hasCommitment[id] = false;
        } catch {}
        // reset commitments each action so subsequent warps do not expire them silently
        hasCommitment[id] = false;
    }

    function registerPrimary(uint256 seed, uint8 yrs) external {
        uint256 id = _pick(seed);
        if (!hasCommitment[id]) return;
        yrs = uint8(bound(yrs, 1, 12));
        bytes4 ID = bytes4(uint32(id));
        bytes32 input = bytes32(abi.encodePacked(yrs, ID, SECRET));
        vm.prank(a);
        try p.register{value: 1 ether}(input) {} catch {}
        hasCommitment[id] = false;
    }

    function renew(uint256 seed, uint8 yrs) external {
        uint256 id = _pick(seed);
        yrs = uint8(bound(yrs, 1, 12));
        bytes4 ID = bytes4(uint32(id));
        bytes5 input = bytes5((uint40(yrs) << 32) | uint40(uint32(ID)));
        address owner = _rawOwner(id);
        if (owner == address(0)) return;
        vm.prank(owner);
        try p.renew{value: 1 ether}(input) {} catch {}
    }

    function setPrimary(uint256 seed) external {
        uint256 id = _pick(seed);
        address owner = _rawOwner(id);
        if (owner == address(0)) return;
        vm.prank(owner);
        try p.setPrimary(bytes4(uint32(id))) {} catch {}
    }

    function clearPrimary(uint8 whoIdx) external {
        uint8 idx = uint8(bound(whoIdx, 0, 2));
        address who = idx == 0 ? a : idx == 1 ? b : c;
        vm.prank(who);
        try p.clearPrimary() {} catch {}
    }

    function transfer(uint256 seed, uint8 toIdx) external {
        uint256 id = _pick(seed);
        address owner = _rawOwner(id);
        if (owner == address(0)) return;
        uint8 idx = uint8(bound(toIdx, 0, 2));
        address to = idx == 0 ? a : idx == 1 ? b : c;
        if (to == owner) return;
        vm.prank(owner);
        try p.transferFrom(owner, to, id) {} catch {}
    }

    function burn(uint256 seed) external {
        uint256 id = _pick(seed);
        address owner = _rawOwner(id);
        if (owner == address(0)) return;
        bytes4 ID = bytes4(uint32(id));
        // Anything may be used; bad preconditions just no-op.
        vm.prank(owner);
        try p.rejectReserve(ID) {
            return;
        } catch {}
        try p.cleanReserve(ID) {} catch {}
    }

    /// @dev Premium reclaim: warp into the 65d premium window of a candidate id, commit, age past
    ///      MIN_COMMITMENT_AGE, then `registerPremium`. Picks the first tracked id whose window is
    ///      still ahead so the walk reliably exercises the path; any failed precondition is a no-op.
    function premiumReclaim(uint256 seed, uint8 yrs) external {
        yrs = uint8(bound(yrs, 1, 12));
        uint256 n = ids.length;
        for (uint256 k; k < n; ++k) {
            uint256 id = ids[bound(seed + k, 0, n - 1)];
            uint256 t = block.timestamp;
            if (!_recordExists(id)) continue; // never minted or tombstone
            uint64 exp = p.expiry(id); // raw deadline
            uint256 premiumStart = uint256(exp) + 300 days;
            if (t >= premiumStart + 65 days - 30) continue; // window already past
            if (t < premiumStart) t = premiumStart + bound(seed, 1, (65 days / 2) - 30);
            bytes4 ID = bytes4(uint32(id));
            vm.warp(t);
            vm.prank(a);
            try p.clearPrimary() {} catch {} // free the HasPrimary precondition
            vm.deal(a, a.balance + 200 ether); // the prank caller pays the reclaim
            bytes32 c = p.makeCommitment(ID, SECRET, a);
            try p.commit{value: 1e12}(c) {
                vm.warp(t + 26);
                bytes32 input = bytes32(abi.encodePacked(yrs, ID, SECRET));
                vm.prank(a);
                try p.registerPremium{value: 100 ether}(input, a) {
                    premiumReclaims++;
                } catch {}
            } catch {}
            return;
        }
    }

    function warp(uint256 delta) external {
        vm.warp(block.timestamp + bound(delta, 0, 400 days));
    }

    // ── views ──
    function _rawOwner(uint256 id) internal view returns (address) {
        try p.ownerOf(id) returns (address o) {
            return o;
        } catch {
            return address(0);
        }
    }

    function _rawRecord(uint256 id) internal view returns (uint64, address) {
        try p.expiry(uint256(uint32(id))) returns (uint64 e) {
            return (e, p.ownerOfId(bytes4(uint32(id))));
        } catch {
            return (0, address(0));
        }
    }

    function _recordExists(uint256 id) internal view returns (bool) {
        try p.expiry(uint256(uint32(id))) returns (uint64 e) {
            return e != 0 && uint256(e) < type(uint64).max - 1;
        } catch {
            return false;
        }
    }
}

contract CoreInvariantTest is Test {
    receive() external payable {}

    Proquint internal p;
    UniversalResolver internal resolver;
    NodeIndex internal index;
    CoreHandler internal handler;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");
    uint256[] internal ids;

    function setUp() public {
        vm.warp(1_700_000_000);
        p = new Proquint(address(this));
        index = new NodeIndex(address(p));
        resolver = new UniversalResolver(address(index));
        p.setDefaultResolver(address(resolver));

        ids.push(uint256(uint32(LibProquint.normalize(bytes4(0x00010002)))));
        ids.push(uint256(uint32(LibProquint.normalize(bytes4(0x00010003)))));
        ids.push(uint256(uint32(LibProquint.normalize(bytes4(0x00020004)))));
        ids.push(uint256(uint32(LibProquint.normalize(bytes4(0x00020003)))));

        // Seed live records so every invariant is meaningful from the first handler call.
        vm.deal(address(this), 10 ether);
        vm.prank(alice);
        p.setAcceptsReserves(true);
        uint256 t = block.timestamp;
        for (uint256 i; i < ids.length; ++i) {
            bytes4 ID = bytes4(uint32(ids[i]));
            bytes32 input = bytes32(abi.encodePacked(uint8(1), ID, bytes27(uint216(7))));
            p.commit{value: 1e12}(p.makeCommitment(ID, bytes27(uint216(7)), alice));
            t += 26;
            vm.warp(t);
            p.registerReserve{value: 1 ether}(input, alice);
        }

        for (uint256 i; i < ids.length; ++i) {
            index.index(bytes4(uint32(ids[i])));
        }

        handler = new CoreHandler(p, alice, bob, carol, ids);
        vm.deal(address(handler), 500 ether);
        targetContract(address(handler));
    }

    function _sumBalances() internal view returns (uint256 sum) {
        sum = p.balanceOf(alice) + p.balanceOf(bob) + p.balanceOf(carol) + p.balanceOf(address(handler))
            + p.balanceOf(address(this));
    }

    /// @dev The tracked universe is bounded by the seeded ids (no phantom supply).
    function invariant_supplyBounded() public view {
        assertLe(p.totalSupply(), ids.length, "supply <= tracked ids");
    }

    /// @dev Tokens are accounted for exactly once.
    function invariant_supplyMatchesBalances() public view {
        assertEq(p.totalSupply(), _sumBalances(), "supply == sum(balances)");
    }

    /// @dev Every primary pointer references an existing token.
    function invariant_primaryPointsAtExistingToken() public view {
        address[3] memory who = [alice, bob, carol];
        for (uint256 i; i < 3; ++i) {
            uint256 primary = p.primaryOf(who[i]);
            if (primary != 0) {
                assertEq(p.ownerOf(primary), who[i], "primary owner matches");
            }
        }
    }

    /// @dev Node index never contradicts live ownership.
    function invariant_nodeIndexConsistent() public view {
        for (uint256 i; i < ids.length; ++i) {
            bytes32 node = index.getNode(bytes4(uint32(ids[i])));
            assertEq(index.ownerOfNode(node), p.ownerOfId(bytes4(uint32(ids[i]))), "node == id view");
        }
    }

    /// @dev The lifecycle quote views agree with the effective-expiry rule.
    function invariant_phaseAndAvailabilityAgree() public view {
        for (uint256 i; i < ids.length; ++i) {
            bytes4 ID = bytes4(uint32(ids[i]));
            assertEq(p.available(ID), uint8(p.phase(ID)) == 0, "available == Free"); // Phase.Free = 0
            assertEq(p.expiry(ID) == 0, p.available(ID), "effective expiry 0 iff available");
        }
    }

    /// @dev The premium-reclaim path succeeds deterministically when driven directly (late-run
    ///      burns tombstone the tracked ids, so a per-run invariant assertion would be flaky).
    function test_premiumReclaim_walkExercisesPath() public {
        for (uint256 i; i < 4; ++i) {
            handler.premiumReclaim(i * 97 + 3, 3);
        }
        assertGt(handler.premiumReclaims(), 0, "no registerPremium succeeded in the walk");
    }

    /// @dev Live ownership is exactly "record exists and is not lapsed".
    function invariant_liveOwnerConsistency() public view {        for (uint256 i; i < ids.length; ++i) {
            uint256 id = ids[i];
            bytes4 ID = bytes4(uint32(id));
            address liveOwner = p.ownerOfId(ID);
            address rawOwner;
            try p.ownerOf(id) returns (address o) {
                rawOwner = o;
            } catch {}
            // Live means `expiry > now` (active only). Through grace/premium the raw record still
            // has an owner but `ownerOfId` is already 0 — that is the documented read surface.
            if (p.expiry(id) > block.timestamp && rawOwner != address(0)) {
                assertEq(liveOwner, rawOwner, "live owner == raw owner");
            } else {
                assertEq(liveOwner, address(0), "no live owner once lapsed/burned");
            }
        }
    }
}
