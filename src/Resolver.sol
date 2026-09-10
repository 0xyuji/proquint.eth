// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {LibBytes} from "solady/utils/LibBytes.sol";
import {LibZip} from "solady/utils/LibZip.sol";
import {EfficientHashLib} from "solady/utils/EfficientHashLib.sol";

interface IRegistryReadable {
    function owner(bytes32 node) external view returns (address);
    function isApprovedForAll(address owner_, address operator) external view returns (bool);
}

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

    event Approval(bytes32 indexed node, address indexed operator, bool approved);
    event RecordUpdated(bytes32 indexed node, bytes32 indexed key);
    event DelegateSet(bytes32 indexed node, address indexed delegateResolver);

    bytes4 internal constant CD_DECOMPRESS_SELECTOR = bytes4(keccak256("cdDecompress(bytes)"));
    bytes4 internal constant FLZ_DECOMPRESS_SELECTOR = bytes4(keccak256("flzDecompress(bytes)"));

    IRegistryReadable public immutable registry;

    mapping(bytes32 node => mapping(bytes32 key => bytes data)) public records;
    mapping(address owner => mapping(bytes32 node => mapping(address operator => bool))) public approval;
    mapping(bytes32 node => address delegateResolver) public delegates;

    constructor(address registry_) {
        require(registry_ != address(0), ZeroAddress());
        registry = IRegistryReadable(registry_);
    }

    function approve(bytes32 node, address operator, bool approved) external {
        require(operator != address(0), ZeroAddress());
        address o = _nodeOwner(node);
        require(msg.sender == o || msg.sender == _contractOwner(o), Unauthorized());
        approval[o][node][operator] = approved;
        emit Approval(node, operator, approved);
    }

    function setDelegate(bytes32 node, address delegate) external {
        address o = _nodeOwner(node);
        require(msg.sender == o || msg.sender == _contractOwner(o), Unauthorized());
        delegates[node] = delegate;
        emit DelegateSet(node, delegate);
    }

    function isApproved(bytes32 node, address operator) external view returns (bool) {
        return _checkAuth(node, operator);
    }

    function _nodeOwner(bytes32 node) internal view returns (address) {
        return registry.owner(node);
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
        records[node][key] = data;
        emit RecordUpdated(node, key);
    }

    function writeBatch(bytes32 node, bytes32[] calldata keys, bytes[] calldata datas) external {
        require(_authorized(node), Unauthorized());
        require(keys.length == datas.length, LengthMismatch());
        unchecked {
            for (uint256 i; i < keys.length; ++i) {
                records[node][keys[i]] = datas[i];
                emit RecordUpdated(node, keys[i]);
            }
        }
    }

    function deleteRecord(bytes32 node, bytes32 key) external {
        require(_authorized(node), Unauthorized());
        delete records[node][key];
        emit RecordUpdated(node, key);
    }

    function deleteBatch(bytes32 node, bytes32[] calldata keys) external {
        require(_authorized(node), Unauthorized());
        unchecked {
            for (uint256 i; i < keys.length; ++i) {
                delete records[node][keys[i]];
                emit RecordUpdated(node, keys[i]);
            }
        }
    }

    function readBatch(bytes32 node, bytes32[] calldata keys) external view returns (bytes[] memory datas) {
        address delegate = delegates[node];
        if (delegate != address(0)) {
            return _delegateReadBatch(delegate, node, keys);
        }
        unchecked {
            datas = new bytes[](keys.length);
            for (uint256 i; i < keys.length; ++i) {
                datas[i] = _getLocal(node, keys[i]);
            }
        }
    }

    fallback(bytes calldata request) external returns (bytes memory) {
        require(request.length > 35, InvalidRequest());
        bytes32 node = bytes32(request[4:36]);

        address delegate = delegates[node];
        if (delegate != address(0)) {
            return _delegateResolve(delegate, request);
        }

        bytes32 key = EfficientHashLib.hashCalldata(request);
        bytes memory local = _getLocal(node, key);
        assembly ("memory-safe") {
            return(add(local, 0x20), mload(local))
        }
    }

    function resolve(bytes calldata name, bytes calldata request) external view returns (bytes memory) {
        if (request.length > 4 && bytes4(request[0:4]) == bytes4(keccak256("multicall(bytes[])"))) {
            // For now, don't delegate in multicall path to avoid memory/calldata issues
            bytes[] memory data = abi.decode(request[4:], (bytes[]));
            return abi.encode(_batchRead(data));
        }
        require(request.length > 35, InvalidRequest());

        bytes32 node = bytes32(request[4:36]);
        address delegate = delegates[node];
        if (delegate != address(0)) {
            return _delegateResolve(delegate, request);
        }

        bytes32 key = EfficientHashLib.hashCalldata(request);
        return _getLocal(node, key);
    }

    function multicall(bytes[] calldata data) external view returns (bytes[] memory results) {
        return _batchRead(data);
    }

    function _batchRead(bytes[] memory calls) internal view returns (bytes[] memory results) {
        unchecked {
            results = new bytes[](calls.length);
            for (uint256 i; i < calls.length; ++i) {
                bytes memory c = calls[i];
                if (c.length <= 35) continue;

                bytes32 node = LibBytes.load(c, 4);
                bytes32 key = EfficientHashLib.hash(c);

                address delegate = delegates[node];
                if (delegate != address(0)) {
                    results[i] = _delegateResolve(delegate, c);
                } else {
                    results[i] = _getLocal(node, key);
                }
            }
        }
    }

    function _getLocal(bytes32 node, bytes32 key) internal view returns (bytes memory) {
        bytes memory data = records[node][key];
        if (data.length < 5) return data;
        bytes4 sig = bytes4(LibBytes.load(data, 0));
        if (sig == CD_DECOMPRESS_SELECTOR) {
            return LibZip.cdDecompress(LibBytes.slice(data, 4));
        }
        if (sig == FLZ_DECOMPRESS_SELECTOR) {
            return LibZip.flzDecompress(LibBytes.slice(data, 4));
        }
        return data;
    }

    function _delegateReadBatch(address delegate, bytes32 node, bytes32[] calldata keys) internal view returns (bytes[] memory datas) {
        try IResolver(delegate).resolve("", abi.encode(node, keys)) returns (bytes memory result) {
            return abi.decode(result, (bytes[]));
        } catch {
            unchecked {
                datas = new bytes[](keys.length);
                for (uint256 i; i < keys.length; ++i) {
                    datas[i] = "";
                }
            }
        }
    }

    function _delegateResolve(address delegate, bytes memory request) internal view returns (bytes memory) {
        try IResolver(delegate).resolve("", request) returns (bytes memory result) {
            return result;
        } catch {
            return "";
        }
    }

    function _delegateMulticall(address delegate, bytes[] calldata data) internal view returns (bytes[] memory results) {
        try IResolver(delegate).resolve("", abi.encode(bytes4(keccak256("multicall(bytes[])")), data)) returns (bytes memory result) {
            return abi.decode(result, (bytes[]));
        } catch {
            unchecked {
                results = new bytes[](data.length);
                for (uint256 i; i < data.length; ++i) {
                    results[i] = "";
                }
            }
        }
    }
}