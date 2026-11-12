// Minimal ABI for the optional `StakeVault` helper (`src/stake/StakeVault.sol`).
// The vault address is read from `Proquint.stakeVault()`; when it is zero the module is off.
export const STAKE_VAULT_ABI = [
  { type: 'function', name: 'valueOf', stateMutability: 'view', inputs: [{ name: 'id', type: 'bytes4' }], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'entitledOf', stateMutability: 'view', inputs: [{ name: 'id', type: 'bytes4' }], outputs: [{ type: 'address' }] },
  { type: 'function', name: 'sharesOf', stateMutability: 'view', inputs: [{ name: 'id', type: 'uint256' }], outputs: [{ type: 'uint128' }] },
  { type: 'function', name: 'pendingPayee', stateMutability: 'view', inputs: [{ name: 'id', type: 'uint256' }], outputs: [{ type: 'address' }] },
  { type: 'function', name: 'totalSharesHeld', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'deposit', stateMutability: 'payable', inputs: [{ name: 'id', type: 'bytes4' }], outputs: [] },
  { type: 'function', name: 'withdraw', stateMutability: 'nonpayable', inputs: [{ name: 'id', type: 'bytes4' }, { name: 'amountInEth', type: 'uint256' }], outputs: [] },
  { type: 'function', name: 'claim', stateMutability: 'nonpayable', inputs: [{ name: 'id', type: 'bytes4' }], outputs: [] },
] as const
