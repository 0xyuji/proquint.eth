// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";
import {LibProquint} from "../utils/LibProquint.sol";

/// @notice Minimal core surface the stake sidecar consumes (all permissionless).
interface IProquintCore {
    function priceWei(uint8 yrs, bool isTwin) external pure returns (uint256);
    function renewPriceWei(uint8 yrs, uint256 remaining, bool isTwin) external pure returns (uint256);
    function registerReserve(bytes32 input, address to) external payable;
    function renew(bytes5 input) external payable returns (uint64);
    function ownerOfId(bytes4 id) external view returns (address);
    function ownerOf(uint256 tokenId) external view returns (address);
    function acceptsReserves(address account) external view returns (bool);
    function expiry(uint256 tokenId) external view returns (uint64);
}

/// @title ReputationStake
/// @notice Optional, fully external stake/reputation layer for Proquint. It holds plain ETH
///         credit per ID and exposes entry points that call the core's permissionless functions:
///         `registerWithStake` (pays `registerReserve` for the depositor) and `renewWithStake`
///         (pays `renew` for the depositor's live name). No core hooks, no stETH dependency.
/// @dev Credit is depositor-bound: the first depositor becomes `creditOwner` and only they can
///      withdraw. Auto-pay is permissionless but only draws while the core owner equals the
///      depositor, so a name sale cannot hand the credit to the buyer.
contract ReputationStake is ReentrancyGuardTransient {
    error ZeroAddress();
    error NotAContract();
    error ZeroAmount();
    error NotCreditOwner();
    error InsufficientCredit();
    error RecipientNotOptedIn();
    error NotDepositorsName();
    error NotRegistered();
    error KeeperLimitedToOneYear();

    event Deposited(bytes4 indexed id, address indexed owner, uint256 amount);
    event Withdrawn(bytes4 indexed id, address indexed owner, uint256 amount);
    event StakedRegister(bytes4 indexed id, address indexed owner, uint256 price);
    event StakedRenew(bytes4 indexed id, uint256 price, uint64 newExpiry);

    IProquintCore public immutable core;

    mapping(uint32 id => uint128 amount) public creditOf;
    mapping(uint32 id => address owner) public creditOwner;

    constructor(address core_) {
        require(core_ != address(0), ZeroAddress());
        require(core_.code.length != 0, NotAContract());
        core = IProquintCore(core_);
    }

    /* ─────────────────────────────── Credit ──────────────────────────────── */

    /// @notice Add ETH credit for `id`. The first depositor becomes the credit owner; after that
    ///         only the credit owner may top up (no third-party capture of the bucket).
    function deposit(bytes4 id) external payable nonReentrant {
        require(msg.value != 0, ZeroAmount());
        bytes4 ID = LibProquint.normalize(id);
        uint32 tokenId = uint32(ID);
        address owner = creditOwner[tokenId];
        if (owner == address(0)) {
            creditOwner[tokenId] = msg.sender;
        } else {
            require(msg.sender == owner, NotCreditOwner());
        }
        uint256 next = creditOf[tokenId] + msg.value;
        require(next <= type(uint128).max, ZeroAmount());
        creditOf[tokenId] = uint128(next);
        emit Deposited(ID, msg.sender, msg.value);
    }

    /// @notice Withdraw credit. Only the depositor-bound credit owner may withdraw.
    function withdraw(bytes4 id, uint256 amount) external nonReentrant {
        require(amount != 0, ZeroAmount());
        uint32 tokenId = uint32(LibProquint.normalize(id));
        require(msg.sender == creditOwner[tokenId], NotCreditOwner());
        uint256 held = creditOf[tokenId];
        require(amount <= held, InsufficientCredit());
        unchecked {
            creditOf[tokenId] = uint128(held - amount);
        }
        (bool ok,) = msg.sender.call{value: amount}("");
        require(ok, ZeroAmount());
        emit Withdrawn(bytes4(tokenId), msg.sender, amount);
    }

    /* ─────────────────────── Staked lifecycle entries ────────────────────── */

    /// @notice Register as a reserve for the caller using their credit for this ID.
    /// @dev The core's reserve path requires the recipient's opt-in; call
    ///      `proquint.setAcceptsReserves(true)` once before using this entry point.
    function registerWithStake(bytes32 input) external nonReentrant {
        (uint8 yrs, bytes4 ID, ) = _decodeInput(input);
        uint32 tokenId = uint32(ID);
        require(msg.sender == creditOwner[tokenId], NotCreditOwner());
        require(core.acceptsReserves(msg.sender), RecipientNotOptedIn());

        uint256 price = core.priceWei(yrs, LibProquint.isTwin(ID));
        _debit(tokenId, price);
        core.registerReserve{value: price}(input, msg.sender);
        emit StakedRegister(ID, msg.sender, price);
    }

    /// @notice Renew a depositor's live name using its credit. Permissionless: keepers, the
    ///         owner, or anyone can trigger it; the credit owner's funds are only used while the
    ///         core owner still matches.
    function renewWithStake(bytes5 input) external nonReentrant returns (uint64 newExpiry) {
        uint8 yrs = uint8(bytes1(input[0]));
        bytes4 ID = LibProquint.normalize(bytes4(input << 8));
        uint32 tokenId = uint32(ID);

        address creditHolder = creditOwner[tokenId];
        if (creditHolder == address(0)) revert NotDepositorsName();
        // Raw owner: `ownerOfId` returns 0 through grace, but grace is exactly when renewal must
        // still work. `ownerOf` reverts only once the record is burned.
        address recordOwner;
        try core.ownerOf(uint256(tokenId)) returns (address o) {
            recordOwner = o;
        } catch {}
        if (recordOwner != creditHolder) revert NotDepositorsName();
        // A keeper (not the credit owner) may only extend by one year; the owner chooses terms.
        if (msg.sender != creditHolder && yrs != 1) revert KeeperLimitedToOneYear();

        uint64 exp = core.expiry(uint256(tokenId));
        if (exp == 0 || exp == type(uint64).max) revert NotRegistered();
        uint256 remaining = exp > block.timestamp ? exp - block.timestamp : 0;
        uint256 price = core.renewPriceWei(yrs, remaining, LibProquint.isTwin(ID));
        _debit(tokenId, price);
        newExpiry = core.renew{value: price}(input);
        emit StakedRenew(ID, price, newExpiry);
    }

    /* ─────────────────────────────── Views ───────────────────────────────── */

    /// @notice Reputation weight for an ID = its prepaid ETH credit.
    function weightOf(bytes4 id) external view returns (uint256) {
        return creditOf[uint32(LibProquint.normalize(id))];
    }

    /* ─────────────────────────────── Internal ────────────────────────────── */

    function _debit(uint32 tokenId, uint256 amount) internal {
        uint256 held = creditOf[tokenId];
        require(amount <= held, InsufficientCredit());
        unchecked {
            creditOf[tokenId] = uint128(held - amount);
        }
    }

    function _decodeInput(bytes32 input) internal pure returns (uint8 yrs, bytes4 ID, bytes27 secret) {
        yrs = uint8(bytes1(input[0]));
        // forge-lint: disable-next-line(unsafe-typecast)
        ID = LibProquint.normalize(bytes4(input << 8));
        // forge-lint: disable-next-line(unsafe-typecast)
        secret = bytes27(input << 40);
    }
}
