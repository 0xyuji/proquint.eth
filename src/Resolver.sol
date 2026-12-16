// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {LibBytes} from "solady/utils/LibBytes.sol";
import {LibZip} from "solady/utils/LibZip.sol";
import {EfficientHashLib} from "solady/utils/EfficientHashLib.sol";
import {INodeSource} from "./INodeSource.sol";

interface IERC173 {
    function owner() external view returns (address);
}

interface IResolver {
    function resolve(bytes calldata name, bytes calldata data) external view returns (bytes memory);
}

/**
 * @title Universal Resolver
 * @notice Universal storage resolver for any namehash-based system (ENS/.eth, Proquint, .wei, .gwei, etc.).
 * @dev Owner-scoped storage: `node → owner → key → bytes`. Keys are
 *      `keccak256(getter calldata)`; reads use the current live node owner.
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
    error NotAContract();

    event Approval(bytes32 indexed node, address indexed operator, bool approved);
    event RecordUpdated(bytes32 indexed node, bytes32 indexed key);
    event DelegateSet(bytes32 indexed node, address indexed delegateResolver);

    bytes4 internal constant CD_DECOMPRESS_SELECTOR = bytes4(keccak256("cdDecompress(bytes)"));
    bytes4 internal constant FLZ_DECOMPRESS_SELECTOR = bytes4(keccak256("flzDecompress(bytes)"));

    /// @dev Abstract ERC-137 node source (not necessarily ENS; usually the NodeIndex adapter).
    INodeSource public immutable nodeSource;

    mapping(bytes32 node => mapping(address owner => mapping(bytes32 key => bytes data))) internal _records;
    mapping(address owner => mapping(bytes32 node => mapping(address operator => bool))) public approval;
    mapping(bytes32 node => address delegateResolver) public delegates;
    /// @dev The owner that set the delegate; inactive while another address owns the node.
    mapping(bytes32 node => address setter) public delegateSetBy;

    constructor(address nodeSource_) {
        require(nodeSource_ != address(0), ZeroAddress());
        require(nodeSource_.code.length != 0, NotAContract());
        nodeSource = INodeSource(nodeSource_);
    }

    function approve(bytes32 node, address operator, bool approved) external {
        require(operator != address(0), ZeroAddress());
        address o = _nodeOwner(node);
        require(msg.sender == o || msg.sender == _contractOwner(o), Unauthorized());
        approval[o][node][operator] = approved;
        emit Approval(node, operator, approved);
    }

    function setDelegate(bytes32 node, address delegate) external {
        // A self-delegate would recurse through `_delegateResolve` on every read and burn all gas;
        // an EOA would shadow local records with empty answers.
        require(delegate != address(this), InvalidDelegate());
        require(delegate == address(0) || delegate.code.length != 0, InvalidDelegate());
        address o = _nodeOwner(node);
        require(msg.sender == o || msg.sender == _contractOwner(o), Unauthorized());
        delegateSetBy[node] = o;
        delegates[node] = delegate;
        emit DelegateSet(node, delegate);
    }

    /// @dev A different owner's delegate is inactive; same-address reacquisition revives it.
    function _activeDelegate(bytes32 node) internal view returns (address) {
        address d = delegates[node];
        if (d == address(0)) return address(0);
        return delegateSetBy[node] == _nodeOwner(node) ? d : address(0);
    }

    function isApproved(bytes32 node, address operator) external view returns (bool) {
        return _checkAuth(node, operator);
    }

    function _nodeOwner(bytes32 node) internal view returns (address) {
        return nodeSource.ownerOfNode(node);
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
        try nodeSource.isApprovedForAll(o, operator) returns (bool ok) {
            if (ok) return true;
        } catch {}
        return operator == _contractOwner(o);
    }

    function _authorized(bytes32 node) internal view returns (bool) {
        return _checkAuth(node, msg.sender);
    }

    /// @notice Raw record for the current live owner. Returns empty while unowned.
    function records(bytes32 node, bytes32 key) external view returns (bytes memory) {
        address owner_ = _nodeOwner(node);
        if (owner_ == address(0)) return "";
        return _records[node][owner_][key];
    }

    function write(bytes32 node, bytes32 key, bytes calldata data) external {
        require(_authorized(node), Unauthorized());
        _records[node][_nodeOwner(node)][key] = data;
        emit RecordUpdated(node, key);
    }

    function writeBatch(bytes32 node, bytes32[] calldata keys, bytes[] calldata datas) external {
        require(_authorized(node), Unauthorized());
        require(keys.length == datas.length, LengthMismatch());
        unchecked {
            for (uint256 i; i < keys.length; ++i) {
                _records[node][_nodeOwner(node)][keys[i]] = datas[i];
                emit RecordUpdated(node, keys[i]);
            }
        }
    }

    function deleteRecord(bytes32 node, bytes32 key) external {
        require(_authorized(node), Unauthorized());
        delete _records[node][_nodeOwner(node)][key];
        emit RecordUpdated(node, key);
    }

    function deleteBatch(bytes32 node, bytes32[] calldata keys) external {
        require(_authorized(node), Unauthorized());
        unchecked {
            for (uint256 i; i < keys.length; ++i) {
                delete _records[node][_nodeOwner(node)][keys[i]];
                emit RecordUpdated(node, keys[i]);
            }
        }
    }

    /// @dev Batch delegation uses the custom wire format `resolve("", abi.encode(node, keys))`
    ///      returning `bytes[]`. This differs from single delegation, which forwards the original
    ///      ENSIP-10 getter calldata. A delegate must implement both to serve both paths.
    function readBatch(bytes32 node, bytes32[] calldata keys) external view returns (bytes[] memory datas) {
        address delegate = _activeDelegate(node);
        if (delegate != address(0)) {
            try IResolver(delegate).resolve("", abi.encode(node, keys)) returns (bytes memory result) {
                if (result.length >= 64) {
                    // Decode via an external self-call so a malformed payload is caught rather than
                    // reverting the whole batch, and only accept a length that matches the request.
                    try this.decodeBatch(result) returns (bytes[] memory decoded) {
                        if (decoded.length == keys.length) return decoded;
                    } catch {}
                }
            } catch {}
            return new bytes[](keys.length);
        }
        unchecked {
            datas = new bytes[](keys.length);
            for (uint256 i; i < keys.length; ++i) {
                datas[i] = _getLocal(node, keys[i]);
            }
        }
    }

    /// @notice ABI-decode a delegate's batch answer (`bytes[]`). External so callers can catch a
    ///         malformed payload; never called directly by users.
    function decodeBatch(bytes calldata result) external pure returns (bytes[] memory) {
        return abi.decode(result, (bytes[]));
    }

    fallback(bytes calldata request) external returns (bytes memory) {
        require(request.length > 35, InvalidRequest());
        bytes32 node = bytes32(request[4:36]);
        address delegate = _activeDelegate(node);
        if (delegate != address(0)) return _delegateResolve(delegate, request);
        bytes memory local = _getLocal(node, EfficientHashLib.hashCalldata(request));
        assembly ("memory-safe") {
            return(add(local, 0x20), mload(local))
        }
    }

    function resolve(bytes calldata name, bytes calldata request) external view returns (bytes memory) {
        if (request.length > 4 && bytes4(request[0:4]) == bytes4(keccak256("multicall(bytes[])"))) {
            bytes[] memory data = abi.decode(request[4:], (bytes[]));
            return abi.encode(_batchRead(data));
        }
        require(request.length > 35, InvalidRequest());
        bytes32 node = bytes32(request[4:36]);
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
            bool hasLast;
            for (uint256 i; i < calls.length; ++i) {
                bytes memory c = calls[i];
                if (c.length <= 35) continue;

                bytes32 node = LibBytes.load(c, 4);
                // Cache the routing decision per node: a multicall usually targets one name, and
                // `_activeDelegate` costs two SLOADs plus an external owner lookup. `hasLast` keeps
                // node 0 from being mistaken for the initial cache state.
                address delegate;
                if (hasLast && node == lastNode) {
                    delegate = lastDelegate;
                } else {
                    delegate = _activeDelegate(node);
                    lastNode = node;
                    lastDelegate = delegate;
                    hasLast = true;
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
        address owner_ = _nodeOwner(node);
        if (owner_ == address(0)) return "";
        bytes memory data = _records[node][owner_][key];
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
