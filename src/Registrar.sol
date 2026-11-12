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
 *      and every reclaim/burn tail is INLINE (no shared `_register`/`_mint`/`_burn` kernel).
 *      `commit`/`register*` carry a transient `noBatching` guard so a bundled tx can't skip the
 *      commit-reveal delay.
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
        return _commitmentOf(LibProquint.normalize(id), secret, recipient);
    }

    /// @dev Digest for an already-normalized id. Kept as the single source of truth: duplicating
    ///      this expression per call site risks a domain-separation divergence.
    function _commitmentOf(bytes4 ID, bytes27 secret, address recipient) internal view returns (bytes32) {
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
     *      in place — its approval and the old owner's pointer/balance are cleared — then the
     *      record is overwritten. Everything here is inline: this is the hot path.
     */
    function register(bytes32 input) external payable noBatching {
        (uint8 yrs, bytes4 ID, bytes27 secret) = _decodeInput(input);
        uint256 price = priceWei(yrs, LibProquint.isTwin(ID));
        require(msg.value >= price, InsufficientPayment());

        uint256 tokenId = uint256(uint32(ID));
        // Availability first: a doomed reveal must not burn the commitment.
        require(block.timestamp >= uint256(_token[tokenId].expiry) + PREMIUM_END, NameNotAvailable());

        // Consume the commitment inline (no shared helper on the hot path).
        {
            bytes32 c = _commitmentOf(ID, secret, msg.sender);
            uint256 committedAt = commitments[c];
            require(block.timestamp <= committedAt + MAX_COMMITMENT_AGE, CommitmentTooOld());
            require(block.timestamp >= committedAt + MIN_COMMITMENT_AGE, CommitmentTooNew());
            delete commitments[c];
        }

        // The caller's primary must be free; a fully-lapsed pointer self-clears.
        uint256 p = _account[msg.sender].primary;
        if (p != 0 && block.timestamp >= uint256(_token[p].expiry) + PREMIUM_END) {
            _account[msg.sender].primary = 0;
            p = 0;
        }
        require(p == 0, HasPrimary());

        // Reclaim in place (or index a fresh slot).
        address prev_ = _token[tokenId].owner;
        if (prev_ == address(0)) {
            unchecked {
                ++_totalSupply;
            }
            _idsByNode[LibProquint.namehash4(ID)] = tokenId;
        } else {
            address vault = stakeVault;
            if (vault != address(0)) {
                try IStakeVault(vault).claim(ID) {} catch {}
            }
            delete _approvals[tokenId];
            if (_account[prev_].primary == tokenId) {
                _account[prev_].primary = 0;
                emit PrimarySet(prev_, 0);
            }
            unchecked {
                --_account[prev_].balance;
            }
            emit Transfer(prev_, address(0), tokenId);
        }

        // Balance cap, then write the record once.
        uint256 bal = _account[msg.sender].balance;
        require(bal < MAX_IDS, TooManyIds());
        unchecked {
            // forge-lint: disable-next-line(unsafe-typecast)
            _account[msg.sender].balance = uint16(bal + 1);
        }
        // forge-lint: disable-next-line(unsafe-typecast)
        _token[tokenId].expiry = uint64(block.timestamp + uint256(yrs) * REGISTRATION_PERIOD);
        _token[tokenId].owner = msg.sender;
        // `0` means "use `defaultResolver`"; a fresh mint writes nothing, a reclaim only resets a
        // custom pointer (saves a cold SSTORE in the common case).
        if (prev_ != address(0)) {
            address resolver_ = defaultResolver;
            if (_resolverOf[tokenId] != resolver_) _resolverOf[tokenId] = resolver_;
        }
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

        uint256 tokenId = uint256(uint32(ID));
        require(block.timestamp >= uint256(_token[tokenId].expiry) + PREMIUM_END, NameNotAvailable());

        {
            bytes32 c = _commitmentOf(ID, secret, to);
            uint256 committedAt = commitments[c];
            require(block.timestamp <= committedAt + MAX_COMMITMENT_AGE, CommitmentTooOld());
            require(block.timestamp >= committedAt + MIN_COMMITMENT_AGE, CommitmentTooNew());
            delete commitments[c];
        }

        address prev_ = _token[tokenId].owner;
        if (prev_ == address(0)) {
            unchecked {
                ++_totalSupply;
            }
            _idsByNode[LibProquint.namehash4(ID)] = tokenId;
        } else {
            address vault = stakeVault;
            if (vault != address(0)) {
                try IStakeVault(vault).claim(ID) {} catch {}
            }
            delete _approvals[tokenId];
            if (_account[prev_].primary == tokenId) {
                _account[prev_].primary = 0;
                emit PrimarySet(prev_, 0);
            }
            unchecked {
                --_account[prev_].balance;
            }
            emit Transfer(prev_, address(0), tokenId);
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
        if (prev_ != address(0)) {
            address resolver_ = defaultResolver;
            if (_resolverOf[tokenId] != resolver_) _resolverOf[tokenId] = resolver_;
        }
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

        // Premium surcharge (inline window + decay).
        uint256 premiumStart = uint256(prev) + GRACE_PERIOD;
        require(
            block.timestamp > premiumStart && block.timestamp < premiumStart + PREMIUM_PERIOD, NotInPremiumPeriod()
        );
        uint256 premium;
        unchecked {
            premium = (PREMIUM_START * (premiumStart + PREMIUM_PERIOD - block.timestamp)) / PREMIUM_PERIOD;
        }
        uint256 totalPrice = priceWei(yrs, LibProquint.isTwin(ID)) + premium;
        require(msg.value >= totalPrice, InsufficientPayment());

        {
            bytes32 c = _commitmentOf(ID, secret, to);
            uint256 committedAt = commitments[c];
            require(block.timestamp <= committedAt + MAX_COMMITMENT_AGE, CommitmentTooOld());
            require(block.timestamp >= committedAt + MIN_COMMITMENT_AGE, CommitmentTooNew());
            delete commitments[c];
        }

        // `to`'s primary must be free: self re-registration or a fully-lapsed pointer self-clears.
        uint256 p = _account[to].primary;
        if (p != 0 && (p == tokenId || block.timestamp >= uint256(_token[p].expiry) + PREMIUM_END)) {
            _account[to].primary = 0;
            p = 0;
        }
        require(p == 0, HasPrimary());

        // Reclaim (unconditional on this path).
        address vault = stakeVault;
        if (vault != address(0)) {
            try IStakeVault(vault).claim(ID) {} catch {}
        }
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
        {
            address resolver_ = defaultResolver;
            if (_resolverOf[tokenId] != resolver_) _resolverOf[tokenId] = resolver_;
        }
        // `_idsByNode` is already set: this path requires a prior registration of the same id.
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

        // `exp` alone distinguishes live (`0 < exp < max`) from burned/never-minted (`0`) and
        // tombstones (`max`), so the owner SLOAD is not needed here.
        require(exp != 0 && exp != type(uint64).max, NotMinted());
        require(block.timestamp <= uint256(exp) + GRACE_PERIOD, Expired());

        uint256 remaining = exp > block.timestamp ? exp - block.timestamp : 0;
        uint256 price = renewPriceWei(yrs, remaining, LibProquint.isTwin(ID));

        // Optional stake: only the record owner may draw; permissionless renewers pay ETH.
        // The helper is external and fully contained — it can never block renewal.
        uint256 rebate;
        if (_token[tokenId].owner == msg.sender) {
            address vault = stakeVault;
            if (vault != address(0)) {
                try IStakeVault(vault).payRenewal(ID, price) returns (uint256 paid) {
                    rebate = paid > price ? price : paid;
                } catch {}
            }
        }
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

        // Burn inline: release any stake first, then clear the record.
        address vault = stakeVault;
        if (vault != address(0)) {
            try IStakeVault(vault).claim(ID) {} catch {}
        }
        delete _approvals[tokenId];
        _token[tokenId].expiry = 0;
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

        address vault = stakeVault;
        if (vault != address(0)) {
            try IStakeVault(vault).claim(ID) {} catch {}
        }
        delete _approvals[tokenId];
        _token[tokenId].expiry = 0;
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

    /// @dev Unpack `input` = bytes1(yrs) ++ bytes4(id) ++ bytes27(secret), normalizing the id.
    function _decodeInput(bytes32 input) internal pure returns (uint8 yrs, bytes4 ID, bytes27 secret) {
        yrs = uint8(bytes1(input[0]));
        // forge-lint: disable-next-line(unsafe-typecast)
        ID = LibProquint.normalize(bytes4(input << 8));
        // forge-lint: disable-next-line(unsafe-typecast)
        secret = bytes27(input << 40);
    }

    /// @dev Exponential rent: `(2^yrs - 1) * PRICE_PER_YEAR`, x5 for twins.
    function priceWei(uint8 yrs, bool isTwin) internal pure returns (uint256 weiAmount) {
        require(yrs > 0 && yrs <= MAX_YEARS, InvalidYears());
        unchecked {
            weiAmount = ((uint256(1) << yrs) - 1) * PRICE_PER_YEAR;
            if (isTwin) weiAmount *= TWIN_MULTIPLIER;
        }
    }

    /// @notice Quote the marginal renew price: only the year boundaries the extension newly
    ///         crosses, `(2^total - 2^floored) * PRICE_PER_YEAR`. The cap is checked on raw
    ///         seconds — `remaining + yrs` may not exceed `MAX_YEARS`.
    /// @dev Exposed as a public quote so clients (and the pricing fuzz tests) do not need to
    ///      simulate `renew`. Flooring `remaining` is deliberate: renewing in yearly increments is
    ///      treated as proof of activity and charged only the marginal `~PRICE_PER_YEAR` per year,
    ///      so an N-year name kept alive by yearly renewals costs `~N * PRICE_PER_YEAR` instead of
    ///      the upfront `(2^N - 1) * PRICE_PER_YEAR`. Long-term prepayment is *not* discounted.
    function renewPriceWei(uint8 yrs, uint256 remaining, bool isTwin) public pure returns (uint256 weiAmount) {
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
