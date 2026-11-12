// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";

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
}

/// @title StakeVault
/// @notice Optional prepaid-renewal stake module for Proquint. Holds stETH for all IDs in one
///         contract and attributes value per ID via Lido shares (Lido's own recommended pattern):
///         `valueOf(id) = getPooledEthByShares(shares[id])`. No basis, no yield accounting, no
///         swaps: renewals draw stETH to the treasury at Lido's share rate, withdrawals deliver
///         stETH to the owner, and the remaining stake always belongs to the entitled party.
/// @dev The core calls `payRenewal` on `renew` and `claim` on reclaim/burn paths, all behind
///      `Config.stakeVault != 0` and try/catch. Nothing here can block naming operations.
contract StakeVault is ReentrancyGuardTransient {
    error ZeroAddress();
    error NotOwner();
    error NotProquint();
    error AmountTooLarge();
    error NothingToWithdraw();

    event Staked(bytes4 indexed id, address indexed owner, uint256 shares);
    event Withdrawn(bytes4 indexed id, address indexed owner, uint256 shares);
    event RenewalPaid(bytes4 indexed id, uint256 paidEth, uint256 shares);
    event Claimed(bytes4 indexed id, address indexed owner, uint256 shares);

    ILido public immutable stETH;
    IProquintOwner public immutable proquint;
    address public immutable treasury;

    mapping(uint256 id => uint128 shares) public sharesOf;
    mapping(uint256 id => address owner) public lastOwner;

    constructor(address stETH_, address proquint_, address treasury_) {
        require(stETH_ != address(0) && proquint_ != address(0) && treasury_ != address(0), ZeroAddress());
        stETH = ILido(stETH_);
        proquint = IProquintOwner(proquint_);
        treasury = treasury_;
    }

    modifier onlyProquint() {
        require(msg.sender == address(proquint), NotProquint());
        _;
    }

    /* ─────────────────────────────── Entry ───────────────────────────────── */

    /// @notice Deposit ETH into `id`'s stake. Only the address currently owning the record.
    function deposit(bytes4 id) external payable nonReentrant {
        require(msg.value != 0, AmountTooLarge());
        require(msg.sender == _entitled(id), NotOwner());
        uint256 shares = stETH.submit{value: msg.value}(address(0));
        _credit(id, msg.sender, shares);
    }

    /// @notice Deposit existing stETH shares (rebase-agnostic path; requires allowance).
    /// @dev Used when Lido's staking rate limit blocks `submit`; same ownership rule.
    function depositShares(bytes4 id, uint256 sharesAmount) external nonReentrant {
        require(sharesAmount != 0, AmountTooLarge());
        require(msg.sender == _entitled(id), NotOwner());
        stETH.transferSharesFrom(msg.sender, address(this), sharesAmount);
        _credit(id, msg.sender, sharesAmount);
    }

    /* ─────────────────────────────── Owner ops ───────────────────────────── */

    /// @notice Withdraw stETH worth `amountInEth` to the entitled party.
    function withdraw(bytes4 id, uint256 amountInEth) external nonReentrant {
        address payee = _entitled(id);
        require(msg.sender == payee, NotOwner());
        uint256 tokenId = uint256(uint32(id));
        uint256 held = sharesOf[tokenId];
        uint256 value = stETH.getPooledEthByShares(held);
        require(amountInEth != 0 && amountInEth <= value, AmountTooLarge());
        uint256 sharesOut;
        if (amountInEth >= value) {
            // Withdrawing the full value exits the position entirely (no dust left behind).
            sharesOut = held;
        } else {
            sharesOut = stETH.getSharesByPooledEth(amountInEth);
            if (sharesOut > held) sharesOut = held;
        }
        unchecked {
            sharesOf[tokenId] = uint128(held - sharesOut);
        }
        lastOwner[uint256(uint32(id))] = payee;
        stETH.transferShares(payee, sharesOut);
        emit Withdrawn(id, payee, sharesOut);
    }

    /* ─────────────────────────────── Core hooks ──────────────────────────── */

    /// @notice Draw up to `maxStEthIn` (ETH terms) of `id`'s stake to the treasury.
    /// @return paidEth The ETH value actually moved (rounds down; shares round up).
    function payRenewal(bytes4 id, uint256 maxStEthIn) external onlyProquint returns (uint256 paidEth) {
        uint256 tokenId = uint256(uint32(id));
        uint256 held = sharesOf[tokenId];
        if (held == 0) return 0;

        uint256 value = stETH.getPooledEthByShares(held);
        paidEth = value < maxStEthIn ? value : maxStEthIn;
        if (paidEth == 0) return 0;

        uint256 sharesOut = stETH.getSharesByPooledEth(paidEth);
        if (sharesOut > held) {
            sharesOut = held;
            paidEth = stETH.getPooledEthByShares(sharesOut);
            if (paidEth == 0) return 0;
        }
        unchecked {
            sharesOf[tokenId] = uint128(held - sharesOut);
        }
        lastOwner[tokenId] = _entitled(id);
        stETH.transferShares(treasury, sharesOut);
        emit RenewalPaid(id, paidEth, sharesOut);
    }

    /// @notice Release the ID's whole stake to the entitled party.
    /// @dev Called by the core before reclaiming/burning a record; permissionless to trigger.
    function claim(bytes4 id) external nonReentrant {
        uint256 tokenId = uint256(uint32(id));
        uint256 held = sharesOf[tokenId];
        if (held == 0) return;
        address payee = _entitled(id);
        if (payee == address(0)) return;
        sharesOf[tokenId] = 0;
        lastOwner[tokenId] = payee;
        stETH.transferShares(payee, held);
        emit Claimed(id, payee, held);
    }

    /* ─────────────────────────────── Views ───────────────────────────────── */

    function valueOf(bytes4 id) external view returns (uint256) {
        uint256 held = sharesOf[uint256(uint32(id))];
        return held == 0 ? 0 : stETH.getPooledEthByShares(held);
    }

    /// @notice Party entitled to the stake: the recorded owner while the record exists,
    ///         otherwise the last owner that interacted with the stake.
    function entitledOf(bytes4 id) public view returns (address) {
        return _entitled(id);
    }

    /* ─────────────────────────────── Internal ────────────────────────────── */

    function _credit(bytes4 id, address owner_, uint256 sharesAmount) internal {
        uint256 tokenId = uint256(uint32(id));
        uint256 held = sharesOf[tokenId];
        unchecked {
            sharesOf[tokenId] = uint128(held + sharesAmount);
        }
        lastOwner[tokenId] = owner_;
        emit Staked(id, owner_, sharesAmount);
    }

    function _entitled(bytes4 id) internal view returns (address) {
        uint256 tokenId = uint256(uint32(id));
        try proquint.ownerOf(tokenId) returns (address owner_) {
            if (owner_ != address(0)) return owner_;
        } catch {}
        return lastOwner[tokenId];
    }
}
