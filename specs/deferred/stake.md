# ReputationStake — optional credit sidecar

Deferred external experiment; not core scope or a deployment requirement. No core hooks/pointers.

- Holds plain-ETH credit per normalized `bytes4` ID. First depositor becomes `creditOwner` and
  is the only address allowed to top up/withdraw.
- API: `deposit(id)`, `withdraw(id, amount)`, `creditOf(id)`, `creditOwner(id)`,
  `registerWithStake(input)`, `renewWithStake(input)`, `weightOf(id)`.
- `registerWithStake` debits `priceWei(yrs)` and calls `registerTo(input, msg.sender)`.
- `renewWithStake` is permissionless, debits the credit owner's bucket while raw `ownerOf` matches
  the credit owner (sale guard), and limits non-credit-owner keepers to 1 year.
- All state-changing entries are `nonReentrant`; state is written before external calls.
  A broken sidecar cannot block core naming/renewal/transfers. Credits are per-ID, not transferable.
- Tests: `test/ReputationStake.t.sol`, `test/StakeReentrancy.t.sol`.
