# Paid renewal (attendance)

One normalized `bytes4` ID = one ERC-721 NFT with expiry. Attendance means a paid renewal by
anyone (owner, supporter, keeper), not a signature.

- `renew(bytes5)` is permissionless through grace inclusive (`now <= expiry + GRACE`); extends
  from old expiry. Raw-seconds cap: `remaining + yrs·365d <= 12·365d`.
- Base `P = 0.000365 ETH` (1 szabo/day). Registration `n` years costs `(2^n − 1)P`.
- Renewal of `n` years with `r` seconds left costs
  `(2^(floor(r/365d)+n) − 2^floor(r/365d))P`; grace uses `r = 0`.
- Yearly-renewal discount is intentional: paying at fractional remaining floors the old years,
  charging only newly crossed boundaries; upfront multi-year prepayment is not discounted.
- Boundary: exactly 365d remaining makes a 1-year extension cost `2P`; one second less costs `P`.
- `renew` is batchable; registration-side calls remain `noBatching`.
