// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {LibProquint} from "./utils/LibProquint.sol";
import {TokenURI} from "./utils/TokenURI.sol";

abstract contract Inbox721 {
    error Unauthorized();
    error ZeroAddress();
    error NotMinted();
    error InvalidTokenId();
    error UnsafeRecipient();
    error Expired();
    error NotOwner();
    error NotPrimary();
    error NotInInbox();
    error NotReceiver();
    error InboxExpired();
    error InboxFull();
    error AlreadyInInbox();
    error HasPrimary();
    error BadState();

    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    event Approval(address indexed owner, address indexed approved, uint256 indexed tokenId);
    event ApprovalForAll(address indexed owner, address indexed operator, bool approved);

    struct NodeRecord {
        address owner;
        address resolver;
        uint64 expiry;
        uint64 inboxExpiry;
    }

    bytes4 internal constant NULL_ID = bytes4(0);
    bytes4 internal constant CONTROL_ID = 0xffffffff;
    address public registrar;
    address public defaultResolver;
    TokenURI public tokenURIGenerator;
    mapping(bytes4 id => NodeRecord nodeRecord) internal _records;
    mapping(bytes32 node => bytes4 id) internal _idsByNode;
    mapping(bytes4 id => address approved) internal _tokenApprovals;
    mapping(address owner => mapping(address operator => bool approved)) internal _operatorApprovals;
    mapping(address user => uint8 count) internal _inboxCount;
    mapping(address user => bytes4 activeId) internal _primary;
    uint256 internal _totalInbox;
    uint256 internal _totalSupply;

    uint256 internal constant BASE_PENDING_PERIOD = 42 days;
    uint256 internal constant MIN_PENDING_PERIOD = 7 days;
    uint8 internal constant MAX_INBOX_COUNT = 45;
    uint64 internal constant TRANSFER_PENALTY = 7 days;
    uint256 internal constant INBOX_DURATION_RANGE = BASE_PENDING_PERIOD - MIN_PENDING_PERIOD;

    constructor(address controlOwner_) {
        require(controlOwner_ != address(0), ZeroAddress());
        // NULL_ID is an unowned tombstone with max expiry: blank space, never registerable.
        _records[NULL_ID] = NodeRecord({owner: address(0), resolver: address(0), expiry: type(uint64).max, inboxExpiry: 0});
        _idsByNode[LibProquint.namehash4(NULL_ID)] = NULL_ID;
        // CONTROL_ID is the admin NFT: max expiry, held by the control owner.
        _records[CONTROL_ID] = NodeRecord({owner: controlOwner_, resolver: address(0), expiry: type(uint64).max, inboxExpiry: 0});
        _idsByNode[LibProquint.namehash4(CONTROL_ID)] = CONTROL_ID;
        _totalSupply = 1;
        tokenURIGenerator = new TokenURI();
        emit Transfer(address(0), controlOwner_, uint256(uint32(CONTROL_ID)));
    }

    modifier onlyRegistrar() {
        _onlyRegistrar();
        _;
    }

    modifier onlyNodeOwner(bytes32 node) {
        _onlyNodeOwner(node);
        _;
    }

    modifier onlyControlOwner() {
        _onlyControlOwner();
        _;
    }

    function _onlyRegistrar() internal view {
        require(msg.sender == registrar, Unauthorized());
    }

    function _onlyNodeOwner(bytes32 node) internal view {
        require(msg.sender == _ownerAtNode(node), Unauthorized());
    }

    function _onlyControlOwner() internal view {
        require(msg.sender == _records[CONTROL_ID].owner, Unauthorized());
    }

    function _transferControlOwnership(address newOwner) internal {
        require(newOwner != address(0), ZeroAddress());
        _records[CONTROL_ID].owner = newOwner;
    }

    function approve(address to, uint256 tokenId) external {
        bytes4 id = _idFromTokenId(tokenId);
        address tokenOwner = _records[id].owner;
        require(msg.sender == tokenOwner || _operatorApprovals[tokenOwner][msg.sender], Unauthorized());
        _tokenApprovals[id] = to;
        emit Approval(tokenOwner, to, tokenId);
    }

    function setApprovalForAll(address operator, bool approved) external {
        _operatorApprovals[msg.sender][operator] = approved;
        emit ApprovalForAll(msg.sender, operator, approved);
    }

    function transferFrom(address from, address to, uint256 tokenId) public {
        _transfer(_idFromTokenId(tokenId), from, to);
    }

    function safeTransferFrom(address from, address to, uint256 tokenId) external {
        safeTransferFrom(from, to, tokenId, "");
    }

    function safeTransferFrom(address from, address to, uint256 tokenId, bytes memory data) public {
        _transfer(_idFromTokenId(tokenId), from, to);
        if (to.code.length > 0) {
            (bool ok, bytes memory ret) = to.call(
                abi.encodeWithSignature(
                    "onERC721Received(address,address,uint256,bytes)", msg.sender, from, tokenId, data
                )
            );
            require(ok && ret.length == 32 && bytes4(ret) == 0x150b7a02, UnsafeRecipient());
        }
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == 0x01ffc9a7 || interfaceId == 0x80ac58cd || interfaceId == 0x5b5e139f;
    }

    function registerPrimary(bytes4 id, address to, uint64 newExpiry) external onlyRegistrar {
        id = LibProquint.normalize(id);
        _registerAvailablePrimary(id, to, newExpiry);
    }

    function registerInbox(bytes4 id, address to, uint64 newExpiry) external onlyRegistrar {
        id = LibProquint.normalize(id);
        _registerAvailableInbox(id, to, newExpiry);
    }

    function registerExpiredPrimary(bytes4 id, address to, uint64 newExpiry) external onlyRegistrar returns (address previousOwner) {
        id = LibProquint.normalize(id);
        previousOwner = _clearExpiredRecord(id).owner;
        _registerFreshPrimary(id, to, newExpiry);
    }

    function renewRecord(bytes4 id, uint64 newExpiry) external onlyRegistrar {
        id = LibProquint.normalize(id);
        NodeRecord storage nodeRecord = _records[id];
        require(nodeRecord.owner != address(0), NotMinted());
        require(newExpiry > nodeRecord.expiry && newExpiry > block.timestamp, BadState());
        nodeRecord.expiry = newExpiry;
    }

    function burnRejectedInbox(bytes4 id, address account) external onlyRegistrar returns (address owner_, uint64 expiry_) {
        id = LibProquint.normalize(id);
        NodeRecord memory nodeRecord = _records[id];
        require(nodeRecord.owner != address(0), NotMinted());
        require(nodeRecord.inboxExpiry != 0, NotInInbox());
        require(nodeRecord.owner == account, NotOwner());
        require(nodeRecord.inboxExpiry >= block.timestamp, InboxExpired());
        owner_ = nodeRecord.owner;
        expiry_ = nodeRecord.expiry;
        _burn(id);
    }

    function burnExpiredInbox(bytes4 id) external onlyRegistrar returns (address owner_, uint64 expiry_) {
        id = LibProquint.normalize(id);
        NodeRecord memory nodeRecord = _records[id];
        require(nodeRecord.owner != address(0), NotMinted());
        require(nodeRecord.inboxExpiry != 0, NotInInbox());
        owner_ = nodeRecord.owner;
        expiry_ = nodeRecord.expiry;
        require(nodeRecord.inboxExpiry < block.timestamp, BadState());
        _burn(id);
    }

    function setResolver(bytes32 node, address newResolver) external onlyNodeOwner(node) {
        bytes4 id = _requireRecordId(node);
        _records[id].resolver = newResolver;
    }

    function setResolver(bytes4 id, address newResolver) external {
        id = LibProquint.normalize(id);
        bytes32 node = LibProquint.namehash4(id);
        require(msg.sender == _ownerAtNode(node), Unauthorized());
        _records[id].resolver = newResolver;
    }

    function inboxExpiry(bytes4 id) external view returns (uint64) {
        id = LibProquint.normalize(id);
        return _records[id].inboxExpiry;
    }

    function expiry(bytes4 id) external view returns (uint64) {
        id = LibProquint.normalize(id);
        return _records[id].expiry;
    }

    function resolver(bytes4 id) external view returns (address) {
        id = LibProquint.normalize(id);
        NodeRecord memory nodeRecord = _records[id];
        if (nodeRecord.resolver != address(0)) return nodeRecord.resolver;
        return defaultResolver;
    }

    function owner(bytes4 id) external view returns (address) {
        id = LibProquint.normalize(id);
        NodeRecord memory nodeRecord = _records[id];
        if (nodeRecord.owner == address(0) || nodeRecord.expiry < block.timestamp) return address(0);
        return nodeRecord.owner;
    }

    function recordExists(bytes4 id) external view returns (bool) {
        id = LibProquint.normalize(id);
        NodeRecord memory nodeRecord = _records[id];
        return nodeRecord.owner != address(0) && nodeRecord.expiry >= block.timestamp;
    }

    function getNode(bytes4 id) external pure returns (bytes32) {
        return LibProquint.namehash4(LibProquint.normalize(id));
    }

    function claimInbox(bytes4 id) external {
        id = LibProquint.normalize(id);
        uint64 ie = _records[id].inboxExpiry;
        require(ie >= block.timestamp, InboxExpired());

        address receiver = _records[id].owner;
        require(receiver == msg.sender, NotReceiver());
        require(_records[id].expiry > block.timestamp, Expired());
        require(!_hasActivePrimary(receiver), HasPrimary());

        _records[id].inboxExpiry = 0;
        unchecked {
            --_inboxCount[receiver];
            --_totalInbox;
        }
        _primary[receiver] = id;
    }

    function moveToInbox(bytes4 id) external {
        _moveToInbox(LibProquint.normalize(id), msg.sender);
    }

    function claimInboxAsPrimary(bytes4 inboxId) external {
        bytes4 id = LibProquint.normalize(inboxId);
        NodeRecord storage inboxRecord = _records[id];

        require(inboxRecord.inboxExpiry >= block.timestamp, InboxExpired());
        require(inboxRecord.expiry > block.timestamp, Expired());
        require(inboxRecord.owner == msg.sender, NotReceiver());

        bytes4 currentPrimary = _primary[msg.sender];
        require(currentPrimary != bytes4(0), NotPrimary());
        NodeRecord storage primaryRecord = _records[currentPrimary];
        require(primaryRecord.expiry > block.timestamp, Expired());

        unchecked {
            primaryRecord.expiry -= TRANSFER_PENALTY;
        }

        primaryRecord.inboxExpiry = _computeInboxExpiry(_inboxCount[msg.sender]);
        inboxRecord.inboxExpiry = 0;
        _primary[msg.sender] = id;
    }

    function _transfer(bytes4 id, address from, address to) internal {
        require(to != address(0), ZeroAddress());

        NodeRecord storage nodeRecord = _records[id];
        require(nodeRecord.owner == from, NotOwner());
        require(nodeRecord.expiry > block.timestamp, Expired());
        require(
            msg.sender == from || msg.sender == _tokenApprovals[id] || _operatorApprovals[from][msg.sender],
            Unauthorized()
        );

        // CONTROL_ID is the admin NFT: it transfers directly and never enters the inbox
        // state machine, so it cannot be burned via rejectInbox/cleanInbox.
        if (id == CONTROL_ID) {
            if (_primary[from] == id) delete _primary[from];
            nodeRecord.owner = to;
            delete _tokenApprovals[id];
            emit Transfer(from, to, uint256(uint32(id)));
            return;
        }

        require(_inboxCount[to] < MAX_INBOX_COUNT, InboxFull());

        if (nodeRecord.inboxExpiry > 0) {
            unchecked {
                --_inboxCount[from];
            }
        } else {
            delete _primary[from];
            unchecked {
                ++_totalInbox;
            }
        }

        unchecked {
            nodeRecord.expiry -= TRANSFER_PENALTY;
        }

        uint8 count;
        unchecked {
            count = ++_inboxCount[to];
        }
        nodeRecord.inboxExpiry = _computeInboxExpiry(count);

        nodeRecord.owner = to;
        delete _tokenApprovals[id];
        emit Transfer(from, to, uint256(uint32(id)));
    }

    function _registerFreshPrimary(bytes4 id, address to, uint64 newExpiry) internal {
        require(to != address(0), ZeroAddress());
        require(newExpiry > block.timestamp, BadState());
        require(!_hasActivePrimary(to), HasPrimary());
        require(_records[id].expiry == 0, Unauthorized());

        _records[id] = NodeRecord({owner: to, resolver: address(0), expiry: newExpiry, inboxExpiry: 0});
        _idsByNode[LibProquint.namehash4(id)] = id;
        delete _tokenApprovals[id];

        unchecked {
            ++_totalSupply;
        }
        _primary[to] = id;

        emit Transfer(address(0), to, uint256(uint32(id)));
    }

    function _registerFreshInbox(bytes4 id, address to, uint64 newExpiry) internal {
        require(to != address(0), ZeroAddress());
        require(newExpiry > block.timestamp, BadState());
        require(_inboxCount[to] < MAX_INBOX_COUNT, InboxFull());
        require(_records[id].expiry == 0, Unauthorized());

        _records[id] = NodeRecord({owner: to, resolver: address(0), expiry: newExpiry, inboxExpiry: 0});
        _idsByNode[LibProquint.namehash4(id)] = id;
        delete _tokenApprovals[id];

        uint8 count;
        unchecked {
            ++_totalSupply;
            count = ++_inboxCount[to];
            ++_totalInbox;
        }
        _records[id].inboxExpiry = _computeInboxExpiry(count);

        emit Transfer(address(0), to, uint256(uint32(id)));
    }

    function _registerAvailablePrimary(bytes4 id, address to, uint64 newExpiry) internal {
        if (_records[id].owner != address(0)) {
            _clearExpiredRecord(id);
        }
        _registerFreshPrimary(id, to, newExpiry);
    }

    function _registerAvailableInbox(bytes4 id, address to, uint64 newExpiry) internal {
        if (_records[id].owner != address(0)) {
            _clearExpiredRecord(id);
        }
        _registerFreshInbox(id, to, newExpiry);
    }

    function _burn(bytes4 id) internal {
        require(id != CONTROL_ID, BadState());
        NodeRecord memory nodeRecord = _records[id];
        require(nodeRecord.owner != address(0), NotMinted());

        if (nodeRecord.inboxExpiry > 0) {
            // state 1
            unchecked {
                --_inboxCount[nodeRecord.owner];
                --_totalInbox;
            }
        } else if (_primary[nodeRecord.owner] == id) {
            // state 2
            delete _primary[nodeRecord.owner];
        } else {
            // fail safe - should never happen
            revert BadState();
        }
        delete _idsByNode[LibProquint.namehash4(id)];
        delete _records[id];
        delete _tokenApprovals[id];
        unchecked {
            --_totalSupply;
        }
        emit Transfer(nodeRecord.owner, address(0), uint256(uint32(id)));
    }
    function _balanceOf(address account) internal view returns (uint256) {
        if (account == address(0)) return 0;
        return _inboxCount[account] + (_primary[account] == bytes4(0) ? 0 : 1);
    }

    function _hasActivePrimary(address user) internal view returns (bool) {
        return _primary[user] != bytes4(0);
    }

    function _idFromTokenId(uint256 tokenId) internal pure returns (bytes4 id) {
        require(tokenId <= type(uint32).max, InvalidTokenId());
        id = LibProquint.normalize(bytes4(uint32(tokenId)));
    }

    function _ownerAtNode(bytes32 node) internal view returns (address) {
        bytes4 id = _idsByNode[node];
        NodeRecord memory nodeRecord = _records[id];
        if (nodeRecord.owner == address(0) || LibProquint.namehash4(id) != node || nodeRecord.expiry < block.timestamp) {
            return address(0);
        }
        return nodeRecord.owner;
    }

    function _requireRecordId(bytes32 node) internal view returns (bytes4 id) {
        id = _idsByNode[node];
        require(_records[id].owner != address(0) && LibProquint.namehash4(id) == node, NotMinted());
    }

    function _moveToInbox(bytes4 id, address account) internal {
        NodeRecord storage nodeRecord = _records[id];
        address tokenOwner = nodeRecord.owner;
        require(tokenOwner == account, NotOwner());
        require(nodeRecord.inboxExpiry == 0, AlreadyInInbox());
        require(_primary[tokenOwner] == id, NotPrimary());
        require(nodeRecord.expiry > block.timestamp, Expired());
        require(_inboxCount[tokenOwner] < MAX_INBOX_COUNT, InboxFull());

        delete _primary[tokenOwner];
        unchecked {
            nodeRecord.expiry -= TRANSFER_PENALTY;
        }

        uint8 count;
        unchecked {
            count = ++_inboxCount[tokenOwner];
            ++_totalInbox;
        }
        nodeRecord.inboxExpiry = _computeInboxExpiry(count);
    }

    function _clearExpiredRecord(bytes4 id) internal returns (NodeRecord memory nodeRecord) {
        nodeRecord = _records[id];
        require(nodeRecord.owner != address(0) && nodeRecord.expiry < block.timestamp, BadState());

        if (nodeRecord.inboxExpiry > 0) {
            unchecked {
                --_inboxCount[nodeRecord.owner];
                --_totalInbox;
            }
        } else if (_primary[nodeRecord.owner] == id) {
            delete _primary[nodeRecord.owner];
        } else {
            revert BadState();
        }

        delete _idsByNode[LibProquint.namehash4(id)];
        delete _records[id];
        delete _tokenApprovals[id];
        unchecked {
            --_totalSupply;
        }
    }

    function _computeInboxExpiry(uint8 count) internal view returns (uint64 ie) {
        uint256 expiryTs = block.timestamp + BASE_PENDING_PERIOD;
        if (count > 1) {
            expiryTs -= (INBOX_DURATION_RANGE * (count - 1)) / (MAX_INBOX_COUNT - 1);
        }
        require(expiryTs <= type(uint64).max, BadState());
        ie = uint64(expiryTs);
    }

}
