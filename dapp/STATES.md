# States

Every part of the dapp that can be in more than one condition, where that is decided, and how to read it.
Four of these are explicit, in three typed, import-free modules under `src/libs/state/`, checked by `npm test`
(Node 22.18 or later, which runs TypeScript as it is; no extra dependency). Each is also put on the page as a
`data-*` attribute where the table says so, so a person in devtools, a browser test and an agent all read the
same word.

Rule for new work: if a screen needs to know "where are we?", add or extend a module here and read it; do not
combine booleans in the component.

## Explicit

| What | Module | States | On the page |
|---|---|---|---|
| Life of a name | `libs/state/lifecycle.ts` | `free` `active` `grace` `premium` `reserved` `burned` (the contract's `phase()`, in its order) | `.profile[data-phase]` |
| What a name's page shows | `libs/state/lifecycle.ts` `nameView` | `invalid` `unconfigured` `checking` `reserved` `burned` `claim` `registered` `unknown` (the phase, or the holder, could not be read) | `.profile[data-view]` |
| One transaction | `libs/state/tx.ts`, `hooks/useTx.ts` | `idle` `wallet` `confirming` `success` `failed` (with a reason: `rejected`, `error`, `reverted`, `replaced` or `unconfirmed`, and a sentence to show) | `.sheet[data-state]`, `.records[data-state]` |
| Claiming a name | `libs/state/claim.ts` | `elsewhere` `connect` `checking` `choose` `mining` `reserve-wallet` `reserve-sending` `reserve-confirming` `waiting` `ready` `claim-wallet` `claim-confirming` `done` | `.claim[data-state]` |

Each module opens with a diagram of its transitions.

- **Transactions.** Extend, Transfer, Burn, set and clear primary, and set resolver all use `useTx()`. A dialog
  is locked only while the wallet is being asked (`wallet`); once the transaction is sent it can be closed. Every
  send names the app's chain, so a wallet on another network refuses instead of sending there. A transaction that
  was rejected, reverted, cancelled or replaced in the wallet, or whose result could not be read, is `failed`: the
  reason is shown, the dialog can be closed, and the button works again. `unconfirmed` never says it failed
  on-chain: it may still have gone through.
- **Claiming.** `ClaimFlow.tsx` still owns the steps and effects that move a claim along (the commit, the proof
  of work, the reveal delay on the chain's clock, the saved reservation); those are the registration logic:
  the same commitment, calls and gates as before. The recipient counts only while "Another address" is the
  choice on screen, and a reservation waiting for another name is pointed at, or dropped once it has expired.
  Its two sends go through wagmi directly, not `useTx()`, with the same guards: the chain is named, and a
  cancelled or replaced transaction is not taken for a success. `claimStage()` names where they stand, and the
  card reads that one word.
- **Availability.** `hooks/useAvailability.ts` keeps its own result type (`available`, `taken`, `grace`…) for the
  claim logic, and now reads the phase by name from `lifecycle.ts`, not by number.

## Left as they are, on purpose

Small, local, and working. Making them formal would add code without removing a way to go wrong.

| What | Where | Conditions |
|---|---|---|
| Address lookup | `components/utils/AddressInput.tsx` | empty, waiting (500 ms after typing), resolving, resolved, error |
| Search box | `components/search/SearchBox.tsx`, `libs/search.ts` | closed or open; the query is `empty`, a `name`, `id`, `address` or `other` (already one typed value) |
| Wrong network notice | `components/utils/NetworkGuard.tsx` | hidden, shown, switching, error |
| Settings | `components/modal/ConfigModal.tsx` | unchanged, changed, invalid; nothing is written until Apply, which reloads the app |
| Event indexer | `hooks/useEventIndexer.ts` | idle or loading, with the last block read |
| Names held by an address | `hooks/useOwnedNames.ts` | loading, error, list |
| Account button | `components/utils/ConnectButton.tsx` | not connected, wrong network, connected (RainbowKit's own) |
| Theme | `hooks/useTheme.ts` | `dark` or `light` |
| Front page headline and search prompt | `components/home/HomePage.tsx`, `SearchBox.tsx` | decoration: rolling or at rest; typing, held or going to dust |

## Checking

- `npm test`: the state tables, every combination, without a browser.
- `npm run lint && npm run build`.
- A full pass on a local chain (`../script/anvil.sh`): claim a name and watch `.claim[data-state]` go
  `choose → mining → reserve-… → waiting → ready → claim-… → done`; reject a transaction in the wallet and see
  `failed` with its reason and an unlocked dialog.
