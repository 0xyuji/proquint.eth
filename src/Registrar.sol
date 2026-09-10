// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {LibProquint} from "./utils/LibProquint.sol";
import {Registry} from "./Registry.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

/**
 * @title Registrar
 * @notice Replaceable business logic layer for proquint registration and renewal.
 */
contract Registrar {
    error Unauthorized();
    error ZeroAddress();
    error InvalidYears();
    error NameNotAvailable();
    error CommitmentExists();
    error CommitmentTooNew();
    error CommitmentTooOld();
    error InsufficientPayment();
    error InboxExpired();
    error InboxNotExpired();
    error NotOwner();
    error NotInInbox();
    error NotInPremiumPeriod();
    error BatchedCallDisallowed();

    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event RegistryUpdated(address indexed oldRegistry, address indexed newRegistry);
    event Committed(bytes32 indexed commitment, address indexed committer);
    event Renewed(bytes4 indexed id, uint64 newExpiry);

    address public owner;
    Registry public registry;

    uint64 internal constant GRACE_PERIOD = 300 days;
    uint64 internal constant PREMIUM_PERIOD = 65 days;
    uint64 internal constant ANYONE_PERIOD = 7 days;
    uint8 internal constant MAX_YEARS = 12;
    uint256 internal constant MIN_COMMITMENT_AGE = 25 seconds;
    uint256 internal constant MAX_COMMITMENT_AGE = 25 minutes;
    uint256 internal constant REGISTRATION_PERIOD = 365 days;
    uint256 internal constant MONTH_DURATION = REGISTRATION_PERIOD / 12;
    uint256 internal constant PREMIUM_START = 65 ether;
    uint256 internal constant PRICE_PER_YEAR = 0.00024 ether;
    uint256 internal constant PRICE_PER_MONTH = 0.00002 ether;
    uint256 internal constant TWIN_MULTIPLIER = 5;

    mapping(bytes32 commitment => uint256 committedAt) public commitments;

    constructor(address owner_, address registry_) {
        require(owner_ != address(0) && registry_ != address(0), ZeroAddress());
        owner = owner_;
        registry = Registry(registry_);
        emit OwnershipTransferred(address(0), owner_);
    }

    modifier onlyOwner() {
        _onlyOwner();
        _;
    }

    modifier noBatching() {
        assembly ("memory-safe") {
            if tload(0) {
                mstore(0x00, shl(224, 0x0102ed7f))
                revert(0x00, 0x04)
            }
            tstore(0, 1)
        }
        _;
    }

    function _onlyOwner() internal view {
        require(msg.sender == owner, Unauthorized());
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), ZeroAddress());
        address prev = owner;
        owner = newOwner;
        emit OwnershipTransferred(prev, newOwner);
    }

    function setRegistry(address newRegistry) external onlyOwner {
        require(newRegistry != address(0), ZeroAddress());
        address old = address(registry);
        registry = Registry(newRegistry);
        emit RegistryUpdated(old, newRegistry);
    }

    /// @notice Withdraw collected registration fees.
    function withdraw() external onlyOwner {
        SafeTransferLib.safeTransferETH(owner, address(this).balance);
    }

    function makeCommitment(bytes4 id, bytes27 secret, address recipient) public pure returns (bytes32) {
        // forge-lint: disable-next-line(asm-keccak256)
        id = LibProquint.normalize(id);
        return keccak256(abi.encodePacked(id, secret, recipient));
    }

    function commit(bytes32 commitment) external noBatching {
        require(block.timestamp > commitments[commitment] + MAX_COMMITMENT_AGE, CommitmentExists());
        commitments[commitment] = block.timestamp;
        emit Committed(commitment, msg.sender);
    }

    /**
     * @notice Register a name to an owner address.
     * @param input Packed as bytes1(yrs) ++ bytes4(id) ++ bytes27(secret).
     */
    function register(bytes32 input) external payable noBatching {
        uint8 yrs = uint8(bytes1(input[0]));
        require(yrs > 0 && yrs <= MAX_YEARS, InvalidYears());

        // forge-lint: disable-next-line(unsafe-typecast)
        bytes4 id = LibProquint.normalize(bytes4(input << 8));
        uint256 price = priceWei(yrs, LibProquint.isTwin(id));
        require(msg.value >= price, InsufficientPayment());
        // forge-lint: disable-next-line(unsafe-typecast)
        bytes27 secret = bytes27(input << 40);
        _consumeCommitment(id, secret, msg.sender);

        uint64 expiry = registry.expiry(id);
        require(expiry == 0 || block.timestamp > uint256(expiry) + GRACE_PERIOD + PREMIUM_PERIOD, NameNotAvailable());

        // forge-lint: disable-next-line(unsafe-typecast)
        uint64 newExpiry = uint64(block.timestamp + uint256(yrs) * REGISTRATION_PERIOD);
        registry.registerPrimary(id, msg.sender, newExpiry);
        _refundExcess(msg.value, price);
    }

    function registerInbox(bytes32 input, address to) external payable noBatching {
        require(to != address(0), ZeroAddress());

        uint8 yrs = uint8(bytes1(input[0]));
        require(yrs > 0 && yrs <= MAX_YEARS, InvalidYears());

        // forge-lint: disable-next-line(unsafe-typecast)
        bytes4 id = LibProquint.normalize(bytes4(input << 8));
        uint256 price = priceWei(yrs, LibProquint.isTwin(id));
        require(msg.value >= price, InsufficientPayment());
        // forge-lint: disable-next-line(unsafe-typecast)
        bytes27 secret = bytes27(input << 40);
        _consumeCommitment(id, secret, to);

        uint64 expiry = registry.expiry(id);
        require(expiry == 0 || block.timestamp > uint256(expiry) + GRACE_PERIOD + PREMIUM_PERIOD, NameNotAvailable());

        // forge-lint: disable-next-line(unsafe-typecast)
        uint64 newExpiry = uint64(block.timestamp + uint256(yrs) * REGISTRATION_PERIOD);
        registry.registerInbox(id, to, newExpiry);
        _refundExcess(msg.value, price);
    }

    function registerPremium(bytes32 input, address to) external payable noBatching {
        require(to != address(0), ZeroAddress());

        uint8 yrs = uint8(bytes1(input[0]));
        require(yrs > 0 && yrs <= MAX_YEARS, InvalidYears());

        // forge-lint: disable-next-line(unsafe-typecast)
        bytes4 id = LibProquint.normalize(bytes4(input << 8));
        // forge-lint: disable-next-line(unsafe-typecast)
        bytes27 secret = bytes27(input << 40);
        _consumeCommitment(id, secret, to);

        uint64 expiry = registry.expiry(id);
        require(expiry < block.timestamp, NameNotAvailable());
        uint64 premiumStart = expiry + GRACE_PERIOD;
        require(block.timestamp >= premiumStart && block.timestamp < premiumStart + PREMIUM_PERIOD, NotInPremiumPeriod());

        uint256 premium;
        unchecked {
            premium = (PREMIUM_START * (PREMIUM_PERIOD - (block.timestamp - premiumStart))) / PREMIUM_PERIOD;
        }

        uint256 totalPrice = priceWei(yrs, LibProquint.isTwin(id)) + premium;
        require(msg.value >= totalPrice, InsufficientPayment());

        // forge-lint: disable-next-line(unsafe-typecast)
        uint64 newExpiry = uint64(block.timestamp + uint256(yrs) * REGISTRATION_PERIOD);
        address previousOwner = registry.registerExpiredPrimary(id, to, newExpiry);

        if (premium > 0 && previousOwner != address(0)) {
            SafeTransferLib.forceSafeTransferETH(previousOwner, premium / 2);
        }
        _refundExcess(msg.value, totalPrice);
    }

    /**
     * @notice Extend expiry for an existing registered name.
     * @param input Packed as bytes1(yrs) ++ bytes4(id).
     */
    function renew(bytes5 input) external payable returns (uint64 newExpiry) {
        uint8 yrs = uint8(bytes1(input[0]));
        require(yrs > 0 && yrs <= MAX_YEARS, InvalidYears());

        // forge-lint: disable-next-line(unsafe-typecast)
        bytes4 id = LibProquint.normalize(bytes4(input << 8));
        uint64 currentExpiry = registry.expiry(id);
        // Reserved IDs (NULL_ID/CONTROL_ID) have max expiry and must revert cleanly,
        // not panic on the uint64 addition below.
        require(currentExpiry != 0 && currentExpiry < type(uint64).max, NameNotAvailable());
        require(block.timestamp <= uint256(currentExpiry) + GRACE_PERIOD, NameNotAvailable());
        uint64 baseExpiry = currentExpiry > block.timestamp ? currentExpiry : uint64(block.timestamp);
        uint256 remaining;
        if (currentExpiry > block.timestamp) {
            unchecked {
                remaining = currentExpiry - block.timestamp;
            }
        }
        require(remaining + uint256(yrs) * REGISTRATION_PERIOD < uint256(MAX_YEARS) * REGISTRATION_PERIOD, InvalidYears());
        uint256 price = renewPriceWei(yrs, remaining, LibProquint.isTwin(id));
        require(msg.value >= price, InsufficientPayment());
        // forge-lint: disable-next-line(unsafe-typecast)
        newExpiry = baseExpiry + uint64(uint256(yrs) * REGISTRATION_PERIOD);

        registry.renewRecord(id, newExpiry);
        _refundExcess(msg.value, price);
        emit Renewed(id, newExpiry);
    }

    function rejectInbox(bytes4 id) external {
        id = LibProquint.normalize(id);
        (address tokenOwner, uint64 exp) = registry.burnRejectedInbox(id, msg.sender);

        uint256 refund;
        uint256 refundRate = _refundRate(id);
        if (exp > block.timestamp) {
            unchecked {
                // forge-lint: disable-next-line(divide-before-multiply)
                refund = ((exp - block.timestamp) / MONTH_DURATION) * refundRate;
            }
        }

        if (refund > 0) SafeTransferLib.safeTransferETH(tokenOwner, refund);
    }

    function cleanInbox(bytes4 id) external {
        id = LibProquint.normalize(id);
        uint64 inboxExpiryTs = registry.inboxExpiry(id);
        require(inboxExpiryTs != 0 && block.timestamp > inboxExpiryTs + ANYONE_PERIOD, InboxNotExpired());
        (address receiver, uint64 exp) = registry.burnExpiredInbox(id);

        uint256 totalRefund;
        uint256 refundRate = _refundRate(id);
        if (exp > block.timestamp) {
            unchecked {
                // forge-lint: disable-next-line(divide-before-multiply)
                totalRefund = ((exp - block.timestamp) / MONTH_DURATION) * refundRate;
            }
        }

        uint256 cleanerReward = refundRate;
        if (totalRefund > cleanerReward * 2) {
            uint256 half = totalRefund / 2;
            SafeTransferLib.forceSafeTransferETH(receiver, half);
            SafeTransferLib.safeTransferETH(msg.sender, half);
        } else {
            SafeTransferLib.safeTransferETH(msg.sender, cleanerReward);
        }
    }

    function _consumeCommitment(bytes4 id, bytes27 secret, address recipient) internal {
        bytes32 c = makeCommitment(id, secret, recipient);
        uint256 committedAt = commitments[c];
        require(block.timestamp <= committedAt + MAX_COMMITMENT_AGE, CommitmentTooOld());
        require(block.timestamp >= committedAt + MIN_COMMITMENT_AGE, CommitmentTooNew());
        delete commitments[c];
    }

    function priceWei(uint8 yrs, bool isTwin) internal pure returns (uint256 weiAmount) {
        require(yrs > 0 && yrs <= MAX_YEARS, InvalidYears());
        unchecked {
            weiAmount = ((uint256(1) << yrs) - 1) * PRICE_PER_YEAR;
            if (isTwin) weiAmount *= TWIN_MULTIPLIER;
        }
    }

    function _refundRate(bytes4 id) internal pure returns (uint256 rate) {
        rate = PRICE_PER_MONTH;
        if (LibProquint.isTwin(id)) {
            rate *= TWIN_MULTIPLIER;
        }
    }

    function renewPriceWei(uint8 yrs, uint256 remaining, bool isTwin) internal pure returns (uint256 weiAmount) {
        require(yrs > 0 && yrs <= MAX_YEARS, InvalidYears());
        unchecked {
            uint256 floored = remaining / REGISTRATION_PERIOD;
            uint256 total = floored + yrs;
            require(total < MAX_YEARS, InvalidYears());
            weiAmount = ((uint256(1) << total) - (uint256(1) << floored)) * PRICE_PER_YEAR;
            if (isTwin) weiAmount *= TWIN_MULTIPLIER;
        }
    }

    function _refundExcess(uint256 paid, uint256 requiredAmount) internal {
        uint256 excess = paid - requiredAmount;
        if (excess > 0) SafeTransferLib.safeTransferETH(msg.sender, excess);
    }
}
