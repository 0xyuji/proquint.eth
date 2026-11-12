// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {LibBytes} from "solady/utils/LibBytes.sol";
import {LibZip} from "solady/utils/LibZip.sol";
import {EfficientHashLib} from "solady/utils/EfficientHashLib.sol";
import {IRegistry} from "./IRegistry.sol";

interface IERC173 {
    function owner() external view returns (address);
}

interface IResolver {
    function resolve(bytes calldata name, bytes calldata data) external view returns (bytes memory);
}

/**
 * @title Universal Resolver
 * @notice Universal storage resolver for any namehash-based system (ENS/.eth, Proquint, .wei, .gwei, etc.).
 * @dev Flat storage: `node → key → bytes`. Keys are `keccak256(getter calldata)`.
 *      Supports delegation to other onchain resolvers for cross-TLD resolution.
 *
 *      Auth: Registry owner + per-node approvals + Registry isApprovedForAll + EIP-173 contract owner.
 *      Compatible with ENSIP-10 resolve() and ENSIP-23 multicall for interoperability.
 */
contract UniversalResolver {
    error Unauthorized();
    error ZeroAddress();
    error LengthMismatch();
    error InvalidRequest();
    error InvalidDelegate();

    event Approval(bytes32 indexed node, address indexed operator, bool approved);
    event RecordUpdated(bytes32 indexed node, bytes32 indexed key);
    event DelegateSet(bytes32 indexed node, address indexed delegateResolver);

    bytes4 internal constant CD_DECOMPRESS_SELECTOR = bytes4(keccak256("cdDecompress(bytes)"));
    bytes4 internal constant FLZ_DECOMPRESS_SELECTOR = bytes4(keccak256("flzDecompress(bytes)"));

    IRegistry public immutable registry;

    mapping(bytes32 node => mapping(bytes32 key => bytes data)) public records;
    mapping(address owner => mapping(bytes32 node => mapping(address operator => bool))) public approval;
    mapping(bytes32 node => address delegateResolver) public delegates;
    /// @dev The owner that set `delegates[node]`. A delegate is only served while its setter is the
    ///      node's current owner, so a previous owner's delegate cannot hijack the next owner.
    mapping(bytes32 node => address setter) public delegateSetBy;

    constructor(address registry_) {
        require(registry_ != address(0), ZeroAddress());
        registry = IRegistry(registry_);
    }

    function approve(bytes32 node, address operator, bool approved) external {
        require(operator != address(0), ZeroAddress());
        address o = _nodeOwner(node);
        require(msg.sender == o || msg.sender == _contractOwner(o), Unauthorized());
        approval[o][node][operator] = approved;
        emit Approval(node, operator, approved);
    }

    function setDelegate(bytes32 node, address delegate) external {
        // A self-delegate would recurse through `_delegateResolve` on every read and burn all gas.
        require(delegate != address(this), InvalidDelegate());
        address o = _nodeOwner(node);
        require(msg.sender == o || msg.sender == _contractOwner(o), Unauthorized());
        delegateSetBy[node] = o;
        delegates[node] = delegate;
        emit DelegateSet(node, delegate);
    }

    /// @dev The node's active delegate: `0` unless a delegate is set and its setter is still the
    ///      current node owner. Clears nothing on-chain; a stale delegate is simply not served.
    function _activeDelegate(bytes32 node) internal view returns (address) {
        address d = delegates[node];
        if (d == address(0)) return address(0);
        return delegateSetBy[node] == _nodeOwner(node) ? d : address(0);
    }

    function isApproved(bytes32 node, address operator) external view returns (bool) {
        return _checkAuth(node, operator);
    }

    function _nodeOwner(bytes32 node) internal view returns (address) {
        return registry.ownerOfNode(node);
    }

    function _contractOwner(address o) internal view returns (address oo) {
        bool is7702;
        bool hasCode;
        assembly ("memory-safe") {
            let p := mload(0x40)
            hasCode := gt(extcodesize(o), 0)
            if hasCode {
                extcodecopy(o, p, 0x00, 0x20)
                is7702 := eq(0xef01, shr(240, mload(p)))
            }
        }
        if (hasCode && !is7702) {
            try IERC173(o).owner() returns (address r) {
                oo = r;
            } catch {}
        }
    }

    function _checkAuth(bytes32 node, address operator) internal view returns (bool) {
        address o = _nodeOwner(node);
        if (o == address(0)) return false;
        if (operator == o || approval[o][node][operator]) return true;
        try registry.isApprovedForAll(o, operator) returns (bool ok) {
            if (ok) return true;
        } catch {}
        return operator == _contractOwner(o);
    }

    function _authorized(bytes32 node) internal view returns (bool) {
        return _checkAuth(node, msg.sender);
    }

    function write(bytes32 node, bytes32 key, bytes calldata data) external {
        require(_authorized(node), Unauthorized());
        _store(node, key, data);
    }

    function writeBatch(bytes32 node, bytes32[] calldata keys, bytes[] calldata datas) external {
        require(_authorized(node), Unauthorized());
        require(keys.length == datas.length, LengthMismatch());
        unchecked {
            for (uint256 i; i < keys.length; ++i) {
                _store(node, keys[i], datas[i]);
            }
        }
    }

    function deleteRecord(bytes32 node, bytes32 key) external {
        require(_authorized(node), Unauthorized());
        _erase(node, key);
    }

    function deleteBatch(bytes32 node, bytes32[] calldata keys) external {
        require(_authorized(node), Unauthorized());
        unchecked {
            for (uint256 i; i < keys.length; ++i) {
                _erase(node, keys[i]);
            }
        }
    }

    /// @dev Single write primitive shared by the single and batch paths.
    function _store(bytes32 node, bytes32 key, bytes calldata data) internal {
        records[node][key] = data;
        emit RecordUpdated(node, key);
    }

    /// @dev Single delete primitive shared by the single and batch paths.
    function _erase(bytes32 node, bytes32 key) internal {
        delete records[node][key];
        emit RecordUpdated(node, key);
    }

    /// @dev Batch delegation uses the custom wire format `resolve("", abi.encode(node, keys))`
    ///      returning `bytes[]`. This differs from single delegation, which forwards the original
    ///      ENSIP-10 getter calldata. A delegate must implement both to serve both paths.
    function readBatch(bytes32 node, bytes32[] calldata keys) external view returns (bytes[] memory datas) {
        (bool handled, bytes[] memory delegated) = _tryDelegateRead(node, keys);
        if (handled) return delegated;
        unchecked {
            datas = new bytes[](keys.length);
            for (uint256 i; i < keys.length; ++i) {
                datas[i] = _getLocal(node, keys[i]);
            }
        }
    }

    /// @dev Try the active delegate for a batch read. Malformed/short answers are treated as
    ///      "not handled" so the local store answers instead of reverting the whole batch.
    function _tryDelegateRead(bytes32 node, bytes32[] calldata keys)
        internal
        view
        returns (bool handled, bytes[] memory decoded)
    {
        address delegate = _activeDelegate(node);
        if (delegate == address(0)) return (false, decoded);
        try IResolver(delegate).resolve("", abi.encode(node, keys)) returns (bytes memory result) {
            if (result.length < 64) return (false, decoded);
            try this.decodeBatch(result) returns (bytes[] memory out) {
                if (out.length == keys.length) return (true, out);
            } catch {}
        } catch {}
        return (false, decoded);
    }

    /// @notice ABI-decode a delegate's batch answer (`bytes[]`). External so callers can catch a
    ///         malformed payload; never called directly by users.
    function decodeBatch(bytes calldata result) external pure returns (bytes[] memory) {
        return abi.decode(result, (bytes[]));
    }

    fallback(bytes calldata request) external returns (bytes memory) {
        require(request.length > 35, InvalidRequest());
        return _route(bytes32(request[4:36]), request);
    }

    function resolve(bytes calldata name, bytes calldata request) external view returns (bytes memory) {
        if (request.length > 4 && bytes4(request[0:4]) == bytes4(keccak256("multicall(bytes[])"))) {
            bytes[] memory data = abi.decode(request[4:], (bytes[]));
            return abi.encode(_batchRead(data));
        }
        require(request.length > 35, InvalidRequest());
        return _route(bytes32(request[4:36]), request);
    }

    /// @dev Route one request: an active delegate answers, otherwise local flat storage.
    function _route(bytes32 node, bytes calldata request) internal view returns (bytes memory) {
        address delegate = _activeDelegate(node);
        if (delegate != address(0)) return _delegateResolve(delegate, request);
        return _getLocal(node, EfficientHashLib.hashCalldata(request));
    }

    function multicall(bytes[] calldata data) external view returns (bytes[] memory results) {
        return _batchRead(data);
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == 0x01ffc9a7 // ERC-165
            || interfaceId == 0x9061b923; // ENSIP-10 resolve(bytes,bytes)
    }

    function _batchRead(bytes[] memory calls) internal view returns (bytes[] memory results) {
        unchecked {
            results = new bytes[](calls.length);
            bytes32 lastNode;
            address lastDelegate;
            for (uint256 i; i < calls.length; ++i) {
                bytes memory c = calls[i];
                if (c.length <= 35) continue;

                bytes32 node = LibBytes.load(c, 4);
                // Cache the routing decision per node: a multicall usually targets one name, and
                // `_activeDelegate` costs two SLOADs plus an external owner lookup.
                address delegate;
                if (node == lastNode) {
                    delegate = lastDelegate;
                } else {
                    delegate = _activeDelegate(node);
                    lastNode = node;
                    lastDelegate = delegate;
                }
                if (delegate != address(0)) {
                    results[i] = _delegateResolve(delegate, c);
                } else {
                    results[i] = _getLocal(node, EfficientHashLib.hash(c));
                }
            }
        }
    }

    function _getLocal(bytes32 node, bytes32 key) internal view returns (bytes memory) {
        bytes memory data = records[node][key];
        if (data.length < 5) return data;
        bytes4 sig = bytes4(LibBytes.load(data, 0));
        if (sig == CD_DECOMPRESS_SELECTOR || sig == FLZ_DECOMPRESS_SELECTOR) {
            // Decompress via an external self-call so a malformed payload falls back to the raw
            // stored bytes instead of reverting the whole read.
            try this.decompress(sig, data) returns (bytes memory out) {
                return out;
            } catch {}
        }
        return data;
    }

    /// @notice Decompress a payload tagged with `CD_DECOMPRESS_SELECTOR` / `FLZ_DECOMPRESS_SELECTOR`.
    ///         External so callers can catch a malformed payload; never called directly by users.
    function decompress(bytes4 sig, bytes calldata data) external pure returns (bytes memory) {
        bytes calldata body = data[4:];
        if (sig == CD_DECOMPRESS_SELECTOR) return LibZip.cdDecompress(body);
        return LibZip.flzDecompress(body);
    }

    function _delegateResolve(address delegate, bytes memory request) internal view returns (bytes memory) {
        try IResolver(delegate).resolve("", request) returns (bytes memory result) {
            return result;
        } catch {
            return "";
        }
    }
}
