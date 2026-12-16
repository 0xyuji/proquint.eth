// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {Config} from "./Config.sol";
import {LibProquint} from "./utils/LibProquint.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

/**
 * @title Registrar
 * @notice The business end of the proquint contract: commit-reveal registration, exponential
 *         pricing, premium re-registration, renewals, reserve burns, and fee custody.
 * @dev Abstract component on `Config` — writes the shared state directly; every lifecycle check
 *      and every reclaim/burn tail is INLINE (no shared `_register`/`_mint`/`_burn` kernel).
 *      `commit` and every `register*` entry point carry the transient `noBatching` guard.
 *      Each transaction may complete at most one guarded call against this deployment; a reverted
 *      attempt rolls back its transient write, and another deployment has independent transient
 *      storage.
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

    /// @dev Digest for an already-normalized id. The two address fields are distinct:
    ///      `recipient` is the mint target; `address(this)` is the deployment domain. Do not
    ///      remove either — the first prevents redirecting a reserve reveal, the second prevents
    ///      replay against another deployment. `commit` separately binds the work to `msg.sender`.
    function _commitmentOf(bytes4 ID, bytes27 secret, address recipient) internal view returns (bytes32) {
        // forge-lint: disable-next-line(asm-keccak256)
        return keccak256(abi.encodePacked(ID, secret, recipient, address(this), block.chainid));
    }

    /// @notice Commit a deployment- and chain-bound digest meeting the current PoW difficulty.
    /// @dev The check is at submission, not reveal: later difficulty changes do not invalidate
    ///      aged commitments. No ETH is accepted by this entry point.
    function commit(bytes32 commitment) external noBatching {
        uint8 bits = minCommitmentBits;
        if (bits != maxCommitmentBits) bits = _settledBits();
        require(
            uint256(keccak256(abi.encodePacked(commitment, msg.sender))) >> (256 - bits) == 0,
            InsufficientWork()
        );
        require(block.timestamp > commitments[commitment] + MAX_COMMITMENT_AGE, CommitmentExists());
        commitments[commitment] = block.timestamp;
        emit Committed(commitment, msg.sender);
    }

    /* ────────────────────────────── Register ──────────────────────────────── */

    /**
     * @notice Register a name as the caller's primary.
     * @param input Packed as bytes1(yrs) ++ bytes4(id) ++ bytes27(secret).
     * @dev A slot is free once `now >= expiry + PREMIUM_END` — `0` (fresh or burned) and `max`
     *      (tombstone) expirations fall out of the same comparison. A lapsed record is reclaimed
     *      in place — its approval and the old owner's pointer/balance are cleared — then the
     *      record is overwritten. The commitment check, availability gate, reclaim and
     *      pricing are inline: this is the hot path.
     */
    function register(bytes32 input) external payable noBatching {
        uint8 yrs = uint8(bytes1(input));
        bytes4 ID = LibProquint.normalize(bytes4(input << 8));
        bytes27 secret = bytes27(input << 40);
        require(yrs > 0 && yrs <= MAX_YEARS, InvalidYears());
        uint256 price;
        unchecked {
            price = ((uint256(1) << yrs) - 1) * PRICE_PER_YEAR;
        }
        require(msg.value >= price, InsufficientPayment());

        // Availability first: a doomed reveal (twin or still taken) must not burn the commitment.
        Token memory tok = _token[ID];
        require(
            !LibProquint.isTwin(ID)
                && (tok.expiry == 0 || block.timestamp >= uint256(tok.expiry) + PREMIUM_END),
            NameNotAvailable()
        );
        uint256 tokenId = uint256(uint32(ID));

        // The caller's primary must be free before the commitment is consumed (a doomed reveal
        // must not burn it); a fully-lapsed pointer self-clears in memory.
        Account memory acct = _account[msg.sender];
        bytes4 p = acct.primary;
        if (p != 0 && block.timestamp >= uint256(_token[p].expiry) + PREMIUM_END) {
            acct.primary = 0;
            p = 0;
        }
        require(p == 0, HasPrimary());

        unchecked {
            bytes32 c = _commitmentOf(ID, secret, msg.sender);
            uint256 committedAt = commitments[c];
            require(committedAt != 0 && block.timestamp <= committedAt + MAX_COMMITMENT_AGE, CommitmentTooOld());
            require(block.timestamp >= committedAt + MIN_COMMITMENT_AGE, CommitmentTooNew());
            delete commitments[c];
        }

        // Reclaim in place (or index a fresh slot).
        address prev_ = tok.owner;
        uint256 newBal = acct.balance;
        if (prev_ == address(0)) {
            unchecked {
                ++_totalSupply;
                ++newBal;
            }
        } else {
            delete _approvals[ID];
            if (prev_ != msg.sender) {
                Account memory prevAcct = _account[prev_];
                if (prevAcct.primary == ID) {
                    prevAcct.primary = 0;
                    emit PrimarySet(prev_, 0);
                }
                unchecked {
                    _account[prev_] = Account({balance: prevAcct.balance - 1, primary: prevAcct.primary});
                    ++newBal;
                }
            }
            emit Transfer(prev_, address(0), tokenId);
        }

        // Balance cap, then write the account and record once each.
        if (prev_ != msg.sender) require(newBal <= MAX_IDS, TooManyIds());
        // forge-lint: disable-next-line(unsafe-typecast)
        _account[msg.sender] = Account({balance: uint16(newBal), primary: ID});
        uint64 newExpiry;
        unchecked {
            // forge-lint: disable-next-line(unsafe-typecast)
            newExpiry = uint64(block.timestamp + uint256(yrs) * REGISTRATION_PERIOD);
        }
        _token[ID] = Token({owner: msg.sender, expiry: newExpiry});
        // `0` means "use `defaultResolver`"; a fresh mint writes nothing, a reclaim only resets a
        // custom pointer (saves a cold SSTORE in the common case).
        if (prev_ != address(0)) {
            // Reset a custom pointer by clearing it: `0` resolves to the live `defaultResolver`,
            // and this cannot leak a prior owner's resolver into a fresh registration.
            delete _resolverOf[ID];
        }
        emit Transfer(address(0), msg.sender, tokenId);
        emit PrimarySet(msg.sender, ID);
        if (minCommitmentBits != maxCommitmentBits) _recordRegistration();

        _refundExcess(msg.value, price);
    }

    /// @notice Register a name into `to`'s reserve (non-primary). Same free-slot gate as
    ///         `register`, minus the primary pointer.
    /// @dev Anyone can pay to mint a reserve to `to`; this does not set `to`'s primary.
    ///      The recipient can burn a reserve; lapsed records are cleared on re-registration.
    function registerTo(bytes32 input, address to) external payable noBatching {
        require(to != address(0), ZeroAddress());
        uint8 yrs = uint8(bytes1(input));
        bytes4 ID = LibProquint.normalize(bytes4(input << 8));
        bytes27 secret = bytes27(input << 40);
        require(yrs > 0 && yrs <= MAX_YEARS, InvalidYears());
        uint256 price;
        unchecked {
            price = ((uint256(1) << yrs) - 1) * PRICE_PER_YEAR;
        }
        require(msg.value >= price, InsufficientPayment());

        Token memory tok = _token[ID];
        require(
            !LibProquint.isTwin(ID)
                && (tok.expiry == 0 || block.timestamp >= uint256(tok.expiry) + PREMIUM_END),
            NameNotAvailable()
        );
        uint256 tokenId = uint256(uint32(ID));

        unchecked {
            bytes32 c = _commitmentOf(ID, secret, to);
            uint256 committedAt = commitments[c];
            require(committedAt != 0 && block.timestamp <= committedAt + MAX_COMMITMENT_AGE, CommitmentTooOld());
            require(block.timestamp >= committedAt + MIN_COMMITMENT_AGE, CommitmentTooNew());
            delete commitments[c];
        }

        address prev_ = tok.owner;
        if (prev_ == address(0)) {
            unchecked {
                ++_totalSupply;
            }
        } else {
            delete _approvals[ID];
            if (_account[prev_].primary == ID) {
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
        uint64 newExpiry;
        unchecked {
            // forge-lint: disable-next-line(unsafe-typecast)
            newExpiry = uint64(block.timestamp + uint256(yrs) * REGISTRATION_PERIOD);
        }
        _token[ID] = Token({owner: to, expiry: newExpiry});
        if (prev_ != address(0)) {
            // Reset a custom pointer by clearing it: `0` resolves to the live `defaultResolver`,
            // and this cannot leak a prior owner's resolver into a fresh registration.
            delete _resolverOf[ID];
        }
        emit Transfer(address(0), to, tokenId);
        if (minCommitmentBits != maxCommitmentBits) _recordRegistration();

        _refundExcess(msg.value, price);
    }

    /// @notice Premium path: replace a name inside its post-grace premium window and make it
    ///         the caller's primary. A burned name is unowned; other lapsed records are
    ///         reclaimed. No free-slot gate is needed here.
    /// @dev The window is half-open: `(expiry + GRACE, expiry + GRACE + PREMIUM)`. At exactly
    ///      `expiry + GRACE` the name is still in grace, so only `renew` is accepted.
    ///      A premium registration always sets the caller's primary; third parties cannot
    ///      target another address (they can use `registerTo` once the name is free).
    function registerPremium(bytes32 input) external payable noBatching {
        address to = msg.sender;
        uint8 yrs = uint8(bytes1(input));
        bytes4 ID = LibProquint.normalize(bytes4(input << 8));
        bytes27 secret = bytes27(input << 40);

        Token memory tok = _token[ID];
        uint64 prev = tok.expiry;
        address prev_ = tok.owner;
        require(prev != 0 && prev <= block.timestamp, NameNotAvailable());
        uint256 tokenId = uint256(uint32(ID));

        // Premium surcharge (inline window + decay).
        uint256 premiumStart = uint256(prev) + GRACE_PERIOD;
        require(block.timestamp > premiumStart && block.timestamp < premiumStart + PREMIUM_PERIOD, NotInPremiumPeriod());
        uint256 premium;
        unchecked {
            premium = (PREMIUM_START * (premiumStart + PREMIUM_PERIOD - block.timestamp)) / PREMIUM_PERIOD;
        }
        require(yrs > 0 && yrs <= MAX_YEARS, InvalidYears());
        uint256 totalPrice;
        unchecked {
            totalPrice = ((uint256(1) << yrs) - 1) * PRICE_PER_YEAR + premium;
        }
        require(msg.value >= totalPrice, InsufficientPayment());

        // `to`'s primary must be free before the commitment is consumed: self re-registration or
        // a fully-lapsed pointer self-clears in memory.
        Account memory acct = _account[to];
        bytes4 p = acct.primary;
        if (p != 0 && (p == ID || block.timestamp >= uint256(_token[p].expiry) + PREMIUM_END)) {
            acct.primary = 0;
            p = 0;
        }
        require(p == 0, HasPrimary());

        unchecked {
            bytes32 c = _commitmentOf(ID, secret, to);
            uint256 committedAt = commitments[c];
            require(committedAt != 0 && block.timestamp <= committedAt + MAX_COMMITMENT_AGE, CommitmentTooOld());
            require(block.timestamp >= committedAt + MIN_COMMITMENT_AGE, CommitmentTooNew());
            delete commitments[c];
        }

        uint256 newBal = acct.balance;
        // Reclaim an owned lapsed record, or mint after a zero-owner burn.
        if (prev_ != address(0)) {
            delete _approvals[ID];
            if (prev_ != to) {
                Account memory prevAcct = _account[prev_];
                if (prevAcct.primary == ID) {
                    prevAcct.primary = 0;
                    emit PrimarySet(prev_, 0);
                }
                unchecked {
                    _account[prev_] = Account({balance: prevAcct.balance - 1, primary: prevAcct.primary});
                    ++newBal;
                }
            }
            emit Transfer(prev_, address(0), tokenId);
        } else {
            unchecked {
                ++_totalSupply;
                ++newBal;
            }
        }

        if (prev_ != to) require(newBal <= MAX_IDS, TooManyIds());
        // forge-lint: disable-next-line(unsafe-typecast)
        _account[to] = Account({balance: uint16(newBal), primary: ID});
        uint64 newExpiry;
        unchecked {
            // forge-lint: disable-next-line(unsafe-typecast)
            newExpiry = uint64(block.timestamp + uint256(yrs) * REGISTRATION_PERIOD);
        }
        _token[ID] = Token({owner: to, expiry: newExpiry});
        if (prev_ != address(0)) delete _resolverOf[ID];
        emit Transfer(address(0), to, tokenId);
        emit PrimarySet(to, ID);
        if (minCommitmentBits != maxCommitmentBits) _recordRegistration();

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
        Token memory tok = _token[ID];
        uint64 exp = tok.expiry;

        // The owner check also rejects zero-owner burned records, whose back-dated
        // expiry is nonzero; zero and max expiry exclude empty slots and tombstones.
        require(exp != 0 && exp != type(uint64).max && tok.owner != address(0), NotMinted());
        require(block.timestamp <= uint256(exp) + GRACE_PERIOD, Expired());

        uint256 remaining;
        unchecked {
            remaining = exp > block.timestamp ? exp - block.timestamp : 0;
        }
        require(yrs > 0 && yrs <= MAX_YEARS && remaining <= uint256(MAX_YEARS) * REGISTRATION_PERIOD - uint256(yrs) * REGISTRATION_PERIOD, InvalidYears());
        uint256 price;
        unchecked {
            uint256 floored = remaining / REGISTRATION_PERIOD;
            price = (((uint256(1) << yrs) - 1) << floored) * PRICE_PER_YEAR;
        }
        require(msg.value >= price, InsufficientPayment());
        unchecked {
            // forge-lint: disable-next-line(unsafe-typecast)
            newExpiry = uint64(uint256(exp) + uint256(yrs) * REGISTRATION_PERIOD);
        }
        _token[ID] = Token({owner: tok.owner, expiry: newExpiry});

        emit Renewed(ID, newExpiry);
        _refundExcess(msg.value, price);
    }

    /* ─────────────────────────────── Burn ─────────────────────────────────── */

    /// @notice Burn an owned reserve. Pays a balance-funded base-day quote with a 30-day floor,
    ///         forfeiting grace and entering a 15-day wait followed by the premium window.
    ///         Only active or fully-free names can be burned — during grace/premium the name must
    ///         ride out the lifecycle (renew or let it lapse) so the premium window can't be skipped.
    function burn(bytes4 id) external {
        bytes4 ID = LibProquint.normalize(id);
        uint256 tokenId = uint256(uint32(ID));
        Token memory tok = _token[ID];
        require(tok.owner == msg.sender, NotOwner());
        Account memory acct = _account[msg.sender];
        require(acct.primary != ID, PrimaryLocked());
        uint64 exp = tok.expiry;
        require(exp > block.timestamp || block.timestamp >= uint256(exp) + PREMIUM_END, Expired());
        // Quote from the expiry already loaded above; avoid a second normalization/owner lookup.
        uint256 remaining;
        uint256 refund;
        unchecked {
            remaining = exp > block.timestamp ? exp - block.timestamp : 0;
            uint256 daysDue = (remaining + 1 days - 1) / 1 days;
            refund = (daysDue < 30 ? 30 : daysDue) * PRICE_PER_DAY;
        }
        uint256 available = address(this).balance;
        if (refund > available) refund = available;

        // Burn inline: clear the owner and deadline together.
        delete _approvals[ID];
        delete _resolverOf[ID];
        unchecked {
            _account[msg.sender] = Account({balance: acct.balance - 1, primary: acct.primary});
            --_totalSupply;
            // Keep a zero-owner record whose back-dated expiry makes the name unavailable for
            // `BURN_WAIT`, then priced for `PREMIUM_PERIOD`, with the standard lifecycle math.
            // forge-lint: disable-next-line(unsafe-typecast)
            _token[ID] = Token({
                owner: address(0),
                expiry: uint64(
                    block.timestamp + BURN_WAIT > GRACE_PERIOD
                        ? block.timestamp + BURN_WAIT - GRACE_PERIOD
                        : 1
                )
            });
        }
        emit Transfer(msg.sender, address(0), tokenId);
        // forge-lint: disable-next-line(unsafe-typecast)
        emit Burned(ID, msg.sender, refund, uint64(block.timestamp + BURN_WAIT));
        if (refund != 0) SafeTransferLib.safeTransferETH(msg.sender, refund);
    }

    /// @notice Refund due for an owner-initiated burn. Zero for unowned names.
    function refundQuote(bytes4 id) public view returns (uint256) {
        bytes4 ID = LibProquint.normalize(id);
        Token memory tok = _token[ID];
        if (tok.owner == address(0)) return 0;
        uint256 exp = tok.expiry;
        unchecked {
            uint256 remaining = exp > block.timestamp ? exp - block.timestamp : 0;
            uint256 daysDue = (remaining + 1 days - 1) / 1 days;
            return (daysDue < 30 ? 30 : daysDue) * PRICE_PER_DAY;
        }
    }

    /* ─────────────────────────────── Admin ────────────────────────────────── */

    /// @notice Withdraw collected registration fees.
    function withdraw() external onlyOwner {
        uint256 balance = address(this).balance;
        emit FeesWithdrawn(msg.sender, balance);
        SafeTransferLib.safeTransferAllETH(msg.sender);
    }

    /* ────────────────────────────── Difficulty ────────────────────────────── */

    /// @notice Current commit difficulty after any pending slow adjustment.
    /// @dev Difficulty is persisted between windows: a busy window raises it by one bit, a quiet
    ///      window lowers it by one bit, and idle windows decay it one bit each, never below the
    ///      owner-set base or above the ceiling. It is not reset to the base each hour.
    function commitmentBits() public view returns (uint8) {
        return _settledBits();
    }

    /// @notice Registrations recorded in the current window.
    function registrationsThisHour() public view returns (uint256) {
        if (block.timestamp >= uint256(_rateWindowStart) + RATE_WINDOW) return 0;
        return _rateCount;
    }

    /// @dev Apply completed-window adjustments without writing state.
    function _settledBits() internal view returns (uint8) {
        uint8 baseBits = minCommitmentBits;
        uint8 maxBits = maxCommitmentBits;
        if (maxBits == baseBits) return baseBits;
        uint256 bits = _currentCommitmentBits;
        uint64 start = _rateWindowStart;
        if (start == 0) return _clampBits(bits, baseBits, maxBits);

        uint256 elapsed = block.timestamp - uint256(start);
        if (elapsed < RATE_WINDOW) return _clampBits(bits, baseBits, maxBits);

        uint256 windows = elapsed / RATE_WINDOW;
        uint32 count = _rateCount;
        if (count >= RATE_HIGH) {
            bits += RATE_ADJUST_BITS;
        } else if (count <= RATE_LOW && bits > 0) {
            bits -= RATE_ADJUST_BITS;
        }
        // Every fully idle window after the observed one also decays one step.
        if (windows > 1) {
            uint256 idleDecay = (windows - 1) * RATE_ADJUST_BITS;
            bits = bits > idleDecay ? bits - idleDecay : 0;
        }
        return _clampBits(bits, baseBits, maxBits);
    }

    function _clampBits(uint256 bits, uint8 baseBits, uint8 maxBits) internal pure returns (uint8) {
        if (bits < baseBits) return baseBits;
        if (bits > maxBits) return maxBits;
        return uint8(bits);
    }

    /// @dev Persist the settled difficulty and start a new observation window. Static difficulty
    ///      skips the write entirely.
    function _recordRegistration() internal {
        if (maxCommitmentBits == minCommitmentBits) return;
        _currentCommitmentBits = _settledBits();
        uint64 start = _rateWindowStart;
        if (start == 0 || block.timestamp >= uint256(start) + RATE_WINDOW) {
            _rateWindowStart = uint64(block.timestamp);
            _rateCount = 1;
        } else {
            unchecked {
                ++_rateCount;
            }
        }
    }

    /* ───────────────────────────── Internal ───────────────────────────────── */

    /// @dev Exponential rent: `(2^yrs - 1) * PRICE_PER_YEAR`.
    function priceWei(uint8 yrs) public pure returns (uint256 weiAmount) {
        require(yrs > 0 && yrs <= MAX_YEARS, InvalidYears());
        unchecked {
            weiAmount = ((uint256(1) << yrs) - 1) * PRICE_PER_YEAR;
        }
    }

    /// @notice Quote the marginal renew price: only the year boundaries the extension newly
    ///         crosses, `(2^total - 2^floored) * PRICE_PER_YEAR`. The cap is checked on raw
    ///         seconds — `remaining + yrs` may not exceed `MAX_YEARS`.
    /// @dev Exposed as a public quote so clients (and the pricing fuzz tests) do not need to
    ///      simulate `renew`. Flooring `remaining` is deliberate: renewing in yearly increments is
    ///      treated as paid attendance and charged only the marginal `~PRICE_PER_YEAR` per year,
    ///      so an N-year name kept alive by yearly renewals costs `~N * PRICE_PER_YEAR` instead of
    ///      the upfront `(2^N - 1) * PRICE_PER_YEAR`. Long-term prepayment is *not* discounted.
    function renewPriceWei(uint8 yrs, uint256 remaining) public pure returns (uint256 weiAmount) {
        unchecked {
            require(
                yrs > 0 && yrs <= MAX_YEARS
                    && remaining <= uint256(MAX_YEARS) * REGISTRATION_PERIOD - uint256(yrs) * REGISTRATION_PERIOD,
                InvalidYears()
            );
            uint256 floored = remaining / REGISTRATION_PERIOD;
            // (2^(floored + yrs) - 2^floored) == (2^yrs - 1) * 2^floored.
            weiAmount = (((uint256(1) << yrs) - 1) << floored) * PRICE_PER_YEAR;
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
