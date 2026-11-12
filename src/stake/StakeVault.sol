// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";
import {LibProquint} from "../utils/LibProquint.sol";

interface ILido {
    function submit(address referral) external payable returns (uint256 shares);
    function balanceOf(address account) external view returns (uint256);
    function getPooledEthByShares(uint256 sharesAmount) external view returns (uint256);
    function getSharesByPooledEth(uint256 ethAmount) external view returns (uint256);
    function transferShares(address recipient, uint256 sharesAmount) external returns (uint256);
    function transferSharesFrom(address sender, address recipient, uint256 sharesAmount)
        external
        returns (uint256);
}

interface IProquintOwner {
    function ownerOf(uint256 tokenId) external view returns (address);
    function expiry(uint256 tokenId) external view returns (uint64);
}

/// @title StakeVault
/// @notice Optional prepaid-renewal stake module for Proquint. Holds stETH for all IDs in one
///         contract and attributes value per ID via Lido shares: `valueOf(id) =
///         getPooledEthByShares(shares[id])`. No basis, no yield accounting, no swaps.
/// @dev Entitlement is sticky under failure: if a release cannot transfer (e.g. Lido is paused)
///      the vault records `pendingPayee[id]`, so a later reclaim by someone else can never
///      redirect the stake. All IDs are normalized internally.
contract StakeVault is ReentrancyGuardTransient {
    error ZeroAddress();
    error NotOwner();
    error NotProquint();
    error AmountTooLarge();
    error NameNotLive();
    error NothingStaked();

    event Staked(bytes4 indexed id, address indexed owner, uint256 shares);
    event Withdrawn(bytes4 indexed id, address indexed owner, uint256 shares);
    event RenewalPaid(bytes4 indexed id, uint256 paidEth, uint256 shares);
    event Claimed(bytes4 indexed id, address indexed owner, uint256 shares);
    event ClaimPending(bytes4 indexed id, address indexed payee, uint256 shares);

    ILido public immutable stETH;
    IProquintOwner public immutable proquint;
    address public immutable treasury;

    mapping(uint256 id => uint128 shares) public sharesOf;
    mapping(uint256 id => address owner) public lastOwner;
    /// @dev Non-zero means a release failed and this party is owed `sharesOf[id]`.
    mapping(uint256 id => address payee) public pendingPayee;
    /// @dev Sum of all `sharesOf`; guards vault rotation in the core.
    uint256 public totalSharesHeld;

    constructor(address stETH_, address proquint_, address treasury_) {
        require(stETH_ != address(0) && proquint_ != address(0) && treasury_ != address(0), ZeroAddress());
        require(treasury_ != stETH_ && treasury_ != address(this), ZeroAddress());
        stETH = ILido(stETH_);
        proquint = IProquintOwner(proquint_);
        treasury = treasury_;
    }

    modifier onlyProquint() {
        require(msg.sender == address(proquint), NotProquint());
        _;
    }

    /* ─────────────────────────────── Entry ───────────────────────────────── */

    /// @notice Deposit ETH into `id`'s stake. Only the live record owner.
    function deposit(bytes4 id) external payable nonReentrant {
        require(msg.value != 0, AmountTooLarge());
        bytes4 ID = LibProquint.normalize(id);
        uint256 tokenId = uint256(uint32(ID));
        require(proquint.expiry(tokenId) > block.timestamp, NameNotLive());
        require(msg.sender == _entitled(tokenId), NotOwner());
        uint256 shares = stETH.submit{value: msg.value}(address(0));
        require(shares != 0, AmountTooLarge());
        uint256 held = sharesOf[tokenId];
        require(held + shares <= type(uint128).max, AmountTooLarge());
        unchecked {
            sharesOf[tokenId] = uint128(held + shares);
            totalSharesHeld += shares;
        }
        lastOwner[tokenId] = msg.sender;
        emit Staked(ID, msg.sender, shares);
    }

    /// @notice Deposit existing stETH for `id` (rate-limit fallback). `amountInEth` is the
    ///         stETH amount, matching Lido's allowance denomination (tokens, not shares).
    function depositStEth(bytes4 id, uint256 amountInEth) external nonReentrant {
        require(amountInEth != 0, AmountTooLarge());
        bytes4 ID = LibProquint.normalize(id);
        uint256 tokenId = uint256(uint32(ID));
        require(proquint.expiry(tokenId) > block.timestamp, NameNotLive());
        require(msg.sender == _entitled(tokenId), NotOwner());
        uint256 shares = stETH.getSharesByPooledEth(amountInEth);
        require(shares != 0, AmountTooLarge());
        stETH.transferSharesFrom(msg.sender, address(this), shares);
        uint256 held = sharesOf[tokenId];
        require(held + shares <= type(uint128).max, AmountTooLarge());
        unchecked {
            sharesOf[tokenId] = uint128(held + shares);
            totalSharesHeld += shares;
        }
        lastOwner[tokenId] = msg.sender;
        emit Staked(ID, msg.sender, shares);
    }

    /* ─────────────────────────────── Owner ops ───────────────────────────── */

    /// @notice Withdraw stETH worth `amountInEth` to the entitled party. Withdrawing the full
    ///         value exits the position entirely.
    function withdraw(bytes4 id, uint256 amountInEth) external nonReentrant {
        bytes4 ID = LibProquint.normalize(id);
        uint256 tokenId = uint256(uint32(ID));
        address payee = _entitled(tokenId);
        require(msg.sender == payee, NotOwner());
        uint256 held = sharesOf[tokenId];
        if (held == 0) revert NothingStaked();
        uint256 value = stETH.getPooledEthByShares(held);
        require(amountInEth != 0 && amountInEth <= value, AmountTooLarge());

        uint256 sharesOut = amountInEth >= value ? held : stETH.getSharesByPooledEth(amountInEth);
        if (sharesOut > held) sharesOut = held;
        unchecked {
            sharesOf[tokenId] = uint128(held - sharesOut);
            totalSharesHeld -= sharesOut;
        }
        lastOwner[tokenId] = payee;
        if (sharesOf[tokenId] == 0) pendingPayee[tokenId] = address(0);
        stETH.transferShares(payee, sharesOut);
        emit Withdrawn(ID, payee, sharesOut);
    }

    /* ─────────────────────────────── Core hooks ──────────────────────────── */

    /// @notice Draw up to `maxStEthIn` (ETH terms) of `id`'s stake to the treasury.
    /// @dev Returns the ETH value actually moved (`getPooledEthByShares(sharesOut)`), so the core
    ///      credits exactly what left the vault. A pending release blocks draws.
    function payRenewal(bytes4 id, uint256 maxStEthIn)
        external
        nonReentrant
        onlyProquint
        returns (uint256 paidEth)
    {
        bytes4 ID = LibProquint.normalize(id);
        uint256 tokenId = uint256(uint32(ID));
        uint256 held = sharesOf[tokenId];
        if (held == 0 || pendingPayee[tokenId] != address(0)) return 0;

        uint256 value = stETH.getPooledEthByShares(held);
        uint256 cap = value < maxStEthIn ? value : maxStEthIn;
        if (cap == 0) return 0;

        uint256 sharesOut = stETH.getSharesByPooledEth(cap);
        if (sharesOut > held) sharesOut = held;
        if (sharesOut == 0) return 0;
        paidEth = stETH.getPooledEthByShares(sharesOut);
        // Lido floors shares→ETH; take one extra share (bounded by the position) so a funded
        // draw covers the quoted price instead of landing 1–2 wei short.
        if (paidEth < cap && sharesOut < held) {
            unchecked {
                ++sharesOut;
            }
            paidEth = stETH.getPooledEthByShares(sharesOut);
        }
        if (paidEth == 0) return 0;

        unchecked {
            sharesOf[tokenId] = uint128(held - sharesOut);
            totalSharesHeld -= sharesOut;
        }
        stETH.transferShares(treasury, sharesOut);
        emit RenewalPaid(ID, paidEth, sharesOut);
    }

    /// @notice Release the ID's whole stake to the entitled party. Never reverts on a failed
    ///         transfer: the beneficiary is recorded in `pendingPayee` instead, so a later
    ///         registration can never inherit it.
    function claim(bytes4 id) external nonReentrant {
        bytes4 ID = LibProquint.normalize(id);
        uint256 tokenId = uint256(uint32(ID));
        uint256 held = sharesOf[tokenId];
        if (held == 0) {
            pendingPayee[tokenId] = address(0);
            return;
        }
        address payee = _entitled(tokenId);
        if (payee == address(0)) return;

        unchecked {
            sharesOf[tokenId] = 0;
            totalSharesHeld -= held;
        }
        lastOwner[tokenId] = payee;
        try stETH.transferShares(payee, held) {
            pendingPayee[tokenId] = address(0);
            emit Claimed(ID, payee, held);
        } catch {
            // Keep the position and pin the beneficiary; only `payee` can take it later.
            sharesOf[tokenId] = uint128(held);
            totalSharesHeld += held;
            pendingPayee[tokenId] = payee;
            emit ClaimPending(ID, payee, held);
        }
    }

    /* ─────────────────────────────── Views ───────────────────────────────── */

    function valueOf(bytes4 id) external view returns (uint256) {
        uint256 held = sharesOf[uint256(uint32(LibProquint.normalize(id)))];
        return held == 0 ? 0 : stETH.getPooledEthByShares(held);
    }

    /// @notice Party entitled to the stake: a pending release first, then the recorded owner,
    ///         then the last owner that interacted with the stake.
    function entitledOf(bytes4 id) public view returns (address) {
        return _entitled(uint256(uint32(LibProquint.normalize(id))));
    }

    /* ─────────────────────────────── Internal ────────────────────────────── */

    function _entitled(uint256 tokenId) internal view returns (address) {
        address pending = pendingPayee[tokenId];
        if (pending != address(0)) return pending;
        try proquint.ownerOf(tokenId) returns (address owner_) {
            if (owner_ != address(0)) return owner_;
        } catch {}
        return lastOwner[tokenId];
    }
}
