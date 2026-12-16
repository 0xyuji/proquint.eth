# Gas notes

Measure each change with same-profile A/B on one exact test, not aggregate `--gas-report` medians:

```shell
forge test --gas-report --match-test '<test>' --match-path <file>
forge test --gas-report --match-contract <Suite>   # rough view only
```

Current hot-path profile (default profile, single-call tests):
- Fresh `register` ≈ 90.3k gas: dominated by two cold nonzero slots (`_token`, `_account`) plus
  supply/commitment bookkeeping.
- `registerTo` ≈ 88.1k; `renew` ≈ 36.6k; `burn` ≈ 53.9k; `commit` ≈ 49.6k; `transferFrom` ≈ 60.6k.
- Core storage state is normalized-`bytes4` keyed; node caching is external (`NodeIndex`).

Applied:
- Inline hot paths (register/burn/renew/transfer/views); shared tails measured ~2.2–2.4k slower.
- Packed `Token`/`Account` slots; supply/owner/difficulty packing; lazy resolver fallback.
- Single-slot token/account memory caches; inline commitment/pricing; static-difficulty fast paths;
  bounded unchecked math.
- `decode`/`decode1` validator mask chains inlined; `TokenURI`/`Resolver` micro-optimizations.
- `L2Registry` repeat `_idsByNode` write skip.

Avoid raw-slot packing or shared register kernels without new A/B evidence.
