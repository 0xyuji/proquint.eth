// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {Config} from "./Config.sol";
import {LibProquint} from "./utils/LibProquint.sol";
import {IStakeVault} from "./stake/IStakeVault.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
/**
 * @title Registrar
 * @notice The business end of the proquint contract: commit-reveal registration, exponential
 *         pricing, premium re-registration, renewals, reserve burns, and fee custody.
 * @dev Abstract component on `Config` — writes the shared state directly; every lifecycle check
 *      is inline. `commit`/`register*` carry a transient `noBatching` guard so a bundled tx can't
 *      skip the commit-reveal delay.
 */
abstract contract Registrar is Config {
    /* ─────────────────────────────── Commit ───────────────────────────────── */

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

    /// @notice Hash a registration intent. The digest binds this contract and chain id, so a
    ///         commitment is only revealable against this deployment on this chain.
    function makeCommitment(bytes4 id, bytes27 secret, address recipient) public view returns (bytes32) {
        bytes4 ID = LibProquint.normalize(id);
        // forge-lint: disable-next-line(asm-keccak256)
        return keccak256(abi.encodePacked(ID, secret, recipient, address(this), block.chainid));
    }

    /// @notice Commit to a registration. The commit fee is non-refundable and accrues to
    ///         `withdraw()`; any overpayment is refunded.
    function commit(bytes32 commitment) external payable noBatching {
        require(msg.value >= COMMIT_FEE, InsufficientCommitFee());
        require(block.timestamp > commitments[commitment] + MAX_COMMITMENT_AGE, CommitmentExists());
        commitments[commitment] = block.timestamp;
        _refundExcess(msg.value, COMMIT_FEE);
        emit Committed(commitment, msg.sender);
    }

    /* ────────────────────────────── Register ──────────────────────────────── */

    /**
     * @notice Register a name as the caller's primary.
     * @param input Packed as bytes1(yrs) ++ bytes4(id) ++ bytes27(secret).
     * @dev A slot is free once `now >= expiry + PREMIUM_END` — `0` (fresh or burned) and `max`
     *      (tombstone) expirations fall out of the same comparison. A lapsed record is reclaimed
     *      in place — its approval and the old owner's pointer/balance are cleared — then
     *      `expiry`/`owner`/`_resolverOf`/`_idsByNode` are each written once.
     */
    function register(bytes32 input) external payable noBatching {
        (uint8 yrs, bytes4 ID, bytes27 secret) = _decodeInput(input);
        uint256 price = priceWei(yrs, LibProquint.isTwin(ID));
        require(msg.value >= price, InsufficientPayment());

        uint256 tokenId = uint256(uint32(ID));
        // Availability is checked before the commitment is consumed, so revealing too early on
        // an unavailable name reverts without burning the commitment.
        require(block.timestamp >= uint256(_token[tokenId].expiry) + PREMIUM_END, NameNotAvailable());
        _consumeCommitment(ID, secret, msg.sender);

        // The caller's primary must be free; a fully-lapsed pointer self-clears.
        _clearDeadPrimary(msg.sender);

        address prev_ = _token[tokenId].owner;
        if (prev_ != address(0)) {
            _claimStake(ID);
            delete _approvals[tokenId];
            if (_account[prev_].primary == tokenId) {
                _account[prev_].primary = 0;
                emit PrimarySet(prev_, 0);
            }
            unchecked {
                --_account[prev_].balance;
            }
            emit Transfer(prev_, address(0), tokenId);
        } else {
            unchecked {
                ++_totalSupply;
            }
            // `node` is deterministic and never deleted, so a reclaim already has this entry.
            _idsByNode[LibProquint.namehash4(ID)] = tokenId;
        }
        // After the reclaim above so re-registering your own dead name at the balance cap works.
        uint256 bal = _account[msg.sender].balance;
        require(bal < MAX_IDS, TooManyIds());
        unchecked {
            // forge-lint: disable-next-line(unsafe-typecast)
            _account[msg.sender].balance = uint16(bal + 1);
        }
        // forge-lint: disable-next-line(unsafe-typecast)
        _token[tokenId].expiry = uint64(block.timestamp + uint256(yrs) * REGISTRATION_PERIOD);
        _token[tokenId].owner = msg.sender;
        _resolverOf[tokenId] = defaultResolver;
        emit Transfer(address(0), msg.sender, tokenId);
        // forge-lint: disable-next-line(unsafe-typecast)
        _account[msg.sender].primary = uint32(tokenId);
        emit PrimarySet(msg.sender, tokenId);

        _refundExcess(msg.value, price);
    }

    /// @notice Register a name into `to`'s reserve (non-primary). Same free-slot gate as
    ///         `register`, minus the primary pointer.
    /// @dev Minting to someone else requires that address to have opted in
    ///      (`Registry.setAcceptsReserves`), so a balance cannot be filled with unsolicited
    ///      reserves to exhaust the `MAX_IDS` cap.
    function registerReserve(bytes32 input, address to) external payable noBatching {
        require(to != address(0), ZeroAddress());
        require(to == msg.sender || _account[to].accepts, UnsolicitedReserve());
        (uint8 yrs, bytes4 ID, bytes27 secret) = _decodeInput(input);
        uint256 price = priceWei(yrs, LibProquint.isTwin(ID));
        require(msg.value >= price, InsufficientPayment());

        // Availability is checked before the commitment is consumed, so revealing too early on
        // an unavailable name reverts without burning the commitment.
        uint256 tokenId = uint256(uint32(ID));
        require(block.timestamp >= uint256(_token[tokenId].expiry) + PREMIUM_END, NameNotAvailable());
        _consumeCommitment(ID, secret, to);

        address prev_ = _token[tokenId].owner;
        if (prev_ != address(0)) {
            _claimStake(ID);
            delete _approvals[tokenId];
            if (_account[prev_].primary == tokenId) {
                _account[prev_].primary = 0;
                emit PrimarySet(prev_, 0);
            }
            unchecked {
                --_account[prev_].balance;
            }
            emit Transfer(prev_, address(0), tokenId);
        } else {
            unchecked {
                ++_totalSupply;
            }
            // `node` is deterministic and never deleted, so a reclaim already has this entry.
            _idsByNode[LibProquint.namehash4(ID)] = tokenId;
        }
        uint256 bal = _account[to].balance;
        require(bal < MAX_IDS, TooManyIds());
        unchecked {
            // forge-lint: disable-next-line(unsafe-typecast)
            _account[to].balance = uint16(bal + 1);
        }
        // forge-lint: disable-next-line(unsafe-typecast)
        _token[tokenId].expiry = uint64(block.timestamp + uint256(yrs) * REGISTRATION_PERIOD);
        _token[tokenId].owner = to;
        _resolverOf[tokenId] = defaultResolver;
        emit Transfer(address(0), to, tokenId);

        _refundExcess(msg.value, price);
    }

    /// @notice Premium path: replace a name inside its post-grace premium window and make it
    ///         `to`'s primary. The window check implies the slot is occupied and lapsed, so the
    ///         reclaim is unconditional — no free-slot gate is needed here.
    /// @dev The window is half-open: `(expiry + GRACE, expiry + GRACE + PREMIUM)`. At exactly
    ///      `expiry + GRACE` the name is still in grace, so only `renew` is accepted.
    ///      Minting to someone else requires that address to have opted in
    ///      (`Registry.setAcceptsReserves`), exactly as `registerReserve` does — this path is
    ///      strictly stronger, since it also points `to`'s primary at the name, so an
    ///      unsolicited mint here would let a payer claim a name *and* a reverse record on
    ///      another address's behalf.
    function registerPremium(bytes32 input, address to) external payable noBatching {
        require(to != address(0), ZeroAddress());
        require(to == msg.sender || _account[to].accepts, UnsolicitedReserve());
        (uint8 yrs, bytes4 ID, bytes27 secret) = _decodeInput(input);

        uint256 tokenId = uint256(uint32(ID));
        uint64 prev = _token[tokenId].expiry;
        address prev_ = _token[tokenId].owner;
        require(prev_ != address(0) && prev <= block.timestamp, NameNotAvailable());
        uint256 premium = _premiumFor(prev);
        uint256 totalPrice = priceWei(yrs, LibProquint.isTwin(ID)) + premium;
        require(msg.value >= totalPrice, InsufficientPayment());
        _consumeCommitment(ID, secret, to);

        _clearPrimaryFor(to, tokenId);

        _claimStake(ID);
        delete _approvals[tokenId];
        if (_account[prev_].primary == tokenId) {
            _account[prev_].primary = 0;
            emit PrimarySet(prev_, 0);
        }
        unchecked {
            --_account[prev_].balance;
        }
        emit Transfer(prev_, address(0), tokenId);

        uint256 bal = _account[to].balance;
        require(bal < MAX_IDS, TooManyIds());
        unchecked {
            // forge-lint: disable-next-line(unsafe-typecast)
            _account[to].balance = uint16(bal + 1);
        }
        // forge-lint: disable-next-line(unsafe-typecast)
        _token[tokenId].expiry = uint64(block.timestamp + uint256(yrs) * REGISTRATION_PERIOD);
        _token[tokenId].owner = to;
        _resolverOf[tokenId] = defaultResolver;
        // `_idsByNode` is already set: the premium path requires a prior registration of the same
        // id, and the node is a deterministic function of the id (`namehash4`), so the mapping is
        // unchanged. No write needed here.
        emit Transfer(address(0), to, tokenId);
        // forge-lint: disable-next-line(unsafe-typecast)
        _account[to].primary = uint32(tokenId);
        emit PrimarySet(to, tokenId);

        _refundExcess(msg.value, totalPrice);
    }

    /* ─────────────────────────────── Renew ────────────────────────────────── */

    /**
     * @notice Extend expiry for an existing registered name.
     * @param input Packed as bytes1(yrs) ++ bytes4(id).
     * @dev The marginal price enforces the total-years cap on raw seconds — `remaining + yrs`
     *      may not exceed `MAX_YEARS` — which is the same bound on `newExpiry`.
     */
    function renew(bytes5 input) external payable returns (uint64 newExpiry) {
        uint8 yrs = uint8(bytes1(input[0]));
        // forge-lint: disable-next-line(unsafe-typecast)
        bytes4 ID = LibProquint.normalize(bytes4(input << 8));
        uint256 tokenId = uint256(uint32(ID));
        uint64 exp = _token[tokenId].expiry;

        // `exp` alone distinguishes live tokens (`0 < exp < max`) from burned/never-minted
        // (`0`) and tombstones (`max`), so the owner SLOAD is not needed here.
        require(exp != 0 && exp != type(uint64).max, NotMinted());
        require(block.timestamp <= uint256(exp) + GRACE_PERIOD, Expired());

        uint256 remaining = exp > block.timestamp ? exp - block.timestamp : 0;
        uint256 price = renewPriceWei(yrs, remaining, LibProquint.isTwin(ID));

        // Optional stake: only the record owner may draw from their own stake; permissionless
        // renewers pay ETH. A helper failure must never block renewal.
        uint256 rebate = _stakeRebate(ID, tokenId, price);
        require(msg.value + rebate >= price, InsufficientPayment());
        // forge-lint: disable-next-line(unsafe-typecast)
        newExpiry = uint64(uint256(exp) + uint256(yrs) * REGISTRATION_PERIOD);
        _token[tokenId].expiry = newExpiry;

        _refundExcess(msg.value + rebate, price);
        emit Renewed(ID, newExpiry);
    }

    /* ─────────────────────────── Reserve burns ────────────────────────────── */

    /// @notice Burn a reserve ID you own (reject a delivery). No refund: the receiver paid nothing.
    ///         Only active or fully-free names can be burned — during grace/premium the name must
    ///         ride out the lifecycle (renew or let it lapse) so the premium window can't be skipped.
    function rejectReserve(bytes4 id) external {
        bytes4 ID = LibProquint.normalize(id);
        uint256 tokenId = uint256(uint32(ID));
        require(_token[tokenId].owner == msg.sender, NotOwner());
        require(_account[msg.sender].primary != tokenId, PrimaryLocked());
        uint64 exp = _token[tokenId].expiry;
        require(exp > block.timestamp || block.timestamp >= uint256(exp) + PREMIUM_END, Expired());
        // Return the burner's remaining stake before the record disappears.
        _claimStake(ID);
        delete _approvals[tokenId];
        _token[tokenId].expiry = 0;
        // `_resolverOf` is intentionally left set: burns clear existence/availability, and a
        // re-registration overwrites the pointer. Keeping the slot avoids a cold clear plus a
        // later cold re-write; normalized reads return 0 for non-live names regardless.
        unchecked {
            --_account[msg.sender].balance;
            --_totalSupply;
        }
        _token[tokenId].owner = address(0);
        emit Transfer(msg.sender, address(0), tokenId);
    }

    /// @notice Burn any fully-free reserve, callable by anyone. A name past `expiry +
    ///         PREMIUM_END` is already re-registrable, so the token is a lapsed record with no
    ///         remaining claim: burning it only releases the holder's `MAX_IDS` balance slot.
    ///         This is the self-healing counterpart to `rejectReserve`, so a balance filled with
    ///         lapsed junk (e.g. pushed by transfers) can be cleared without the holder acting.
    /// @dev Not allowed on a primary (the holder clears it with `Registry.clearPrimary` first).
    function cleanReserve(bytes4 id) external {
        bytes4 ID = LibProquint.normalize(id);
        uint256 tokenId = uint256(uint32(ID));
        address owner_ = _token[tokenId].owner;
        require(owner_ != address(0), NotMinted());
        require(_account[owner_].primary != tokenId, PrimaryLocked());
        require(block.timestamp >= uint256(_token[tokenId].expiry) + PREMIUM_END, Expired());
        // Release the holder's stake before the record disappears: after the burn the raw
        // record is gone, and a later fresh registration must never inherit it.
        _claimStake(ID);
        delete _approvals[tokenId];
        _token[tokenId].expiry = 0;
        // See `rejectReserve`: the resolver pointer intentionally survives the burn.
        unchecked {
            --_account[owner_].balance;
            --_totalSupply;
        }
        _token[tokenId].owner = address(0);
        emit Transfer(owner_, address(0), tokenId);
    }

    /* ─────────────────────────────── Admin ────────────────────────────────── */

    /// @notice Withdraw collected registration fees.
    function withdraw() external onlyOwner {
        SafeTransferLib.safeTransferAllETH(msg.sender);
    }

    /* ───────────────────────────── Internal ───────────────────────────────── */

    /// @dev Release an ID's optional stake to its entitled party. Failure is swallowed so a
    ///      misbehaving module can never block registration, renewal, or burning.
    function _claimStake(bytes4 ID) internal {
        address vault = stakeVault;
        if (vault == address(0)) return;
        try IStakeVault(vault).claim(ID) {} catch {}
    }

    /// @dev Renewal rebate from the optional stake. Only the record owner may draw; externals are
    ///      contained so the module can never block renewal, and the credit is clamped to price.
    function _stakeRebate(bytes4 ID, uint256 tokenId, uint256 price) internal returns (uint256 rebate) {
        address vault = stakeVault;
        if (vault == address(0) || _token[tokenId].owner != msg.sender) return 0;
        try IStakeVault(vault).payRenewal(ID, price) returns (uint256 paid) {
            rebate = paid > price ? price : paid;
        } catch {}
    }

    /// @dev Clear `account`'s primary when the record it points at is fully lapsed.
    function _clearDeadPrimary(address account) internal {
        uint256 p = _account[account].primary;
        if (p != 0 && block.timestamp >= uint256(_token[p].expiry) + PREMIUM_END) {
            _account[account].primary = 0;
            p = 0;
        }
        require(p == 0, HasPrimary());
    }

    /// @dev Premium surcharge for a lapsed record; reverts outside the half-open window.
    function _premiumFor(uint64 prev) internal view returns (uint256 premium) {
        uint256 premiumStart = uint256(prev) + GRACE_PERIOD;
        require(
            block.timestamp > premiumStart && block.timestamp < premiumStart + PREMIUM_PERIOD, NotInPremiumPeriod()
        );
        unchecked {
            premium = (PREMIUM_START * (premiumStart + PREMIUM_PERIOD - block.timestamp)) / PREMIUM_PERIOD;
        }
    }

    /// @dev Clear `account`'s primary when it points at `tokenId` (self re-registration) or a
    ///      fully-lapsed name; anything else conflicts with the premium mint.
    function _clearPrimaryFor(address account, uint256 tokenId) internal {
        uint256 p = _account[account].primary;
        if (p != 0 && (p == tokenId || block.timestamp >= uint256(_token[p].expiry) + PREMIUM_END)) {
            _account[account].primary = 0;
            p = 0;
        }
        require(p == 0, HasPrimary());
    }

    /// @dev Unpack `input` = bytes1(yrs) ++ bytes4(id) ++ bytes27(secret), normalizing the id.
    function _decodeInput(bytes32 input) internal pure returns (uint8 yrs, bytes4 ID, bytes27 secret) {
        yrs = uint8(bytes1(input[0]));
        // forge-lint: disable-next-line(unsafe-typecast)
        ID = LibProquint.normalize(bytes4(input << 8));
        // forge-lint: disable-next-line(unsafe-typecast)
        secret = bytes27(input << 40);
    }

    /// @dev Shared commit-reveal gate: commitment must be past `MIN_COMMITMENT_AGE` and within
    ///      `MAX_COMMITMENT_AGE` of its `commit` timestamp; consumed on use.
    function _consumeCommitment(bytes4 id, bytes27 secret, address recipient) internal {
        bytes32 c = makeCommitment(id, secret, recipient);
        uint256 committedAt = commitments[c];
        require(block.timestamp <= committedAt + MAX_COMMITMENT_AGE, CommitmentTooOld());
        require(block.timestamp >= committedAt + MIN_COMMITMENT_AGE, CommitmentTooNew());
        delete commitments[c];
    }

    /// @dev Exponential rent: `(2^yrs - 1) * PRICE_PER_YEAR`, x5 for twins.
    function priceWei(uint8 yrs, bool isTwin) internal pure returns (uint256 weiAmount) {
        require(yrs > 0 && yrs <= MAX_YEARS, InvalidYears());
        unchecked {
            weiAmount = ((uint256(1) << yrs) - 1) * PRICE_PER_YEAR;
            if (isTwin) weiAmount *= TWIN_MULTIPLIER;
        }
    }

    /// @dev Marginal renew price: pay only for the year boundaries the extension newly crosses,
    ///      `(2^total - 2^floored) * PRICE_PER_YEAR`. The cap is checked on raw seconds —
    ///      `remaining + yrs` may not exceed `MAX_YEARS`.
    ///      Flooring `remaining` is deliberate: renewing in yearly increments is treated as proof
    ///      of activity and charged only the marginal `~PRICE_PER_YEAR` per year, so an N-year name
    ///      kept alive by yearly renewals costs `~N * PRICE_PER_YEAR` instead of the upfront
    ///      `(2^N - 1) * PRICE_PER_YEAR`. Long-term prepayment is intentionally *not* discounted.
    function renewPriceWei(uint8 yrs, uint256 remaining, bool isTwin) internal pure returns (uint256 weiAmount) {
        require(
            yrs > 0 && remaining + uint256(yrs) * REGISTRATION_PERIOD <= uint256(MAX_YEARS) * REGISTRATION_PERIOD,
            InvalidYears()
        );
        unchecked {
            uint256 floored = remaining / REGISTRATION_PERIOD;
            weiAmount = ((uint256(1) << (floored + yrs)) - (uint256(1) << floored)) * PRICE_PER_YEAR;
            if (isTwin) weiAmount *= TWIN_MULTIPLIER;
        }
    }

    function _refundExcess(uint256 paid, uint256 requiredAmount) internal {
        // Callers require `paid >= requiredAmount`, so the subtraction cannot underflow.
        unchecked {
            uint256 excess = paid - requiredAmount;
            if (excess > 0) SafeTransferLib.safeTransferETH(msg.sender, excess);
        }
    }
}
