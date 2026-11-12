// ABIs for the Proquint system — one contract:
//   Proquint is Registry + Registrar + ERC-721 (abstract components merged into a single
//   deployment over a shared Config). Both ABI lists target the same contract address.

export const PROQUINT_ABI = [
  // ============ Quotes ============
  {
    type: 'function', name: 'renewPriceWei', stateMutability: 'pure',
    inputs: [{ name: 'yrs', type: 'uint8' }, { name: 'remaining', type: 'uint256' }, { name: 'isTwin', type: 'bool' }],
    outputs: [{ type: 'uint256' }],
  },

  // ============ Stake module (optional) ============
  { type: 'function', name: 'stakeVault', stateMutability: 'view', inputs: [], outputs: [{ type: 'address' }] },
  {
    type: 'function', name: 'setStakeVault', stateMutability: 'nonpayable',
    inputs: [{ name: 'newVault', type: 'address' }], outputs: [],
  },

  // ============ ERC-721 ============
  { type: 'function', name: 'name', stateMutability: 'view', inputs: [], outputs: [{ type: 'string' }] },
  { type: 'function', name: 'symbol', stateMutability: 'view', inputs: [], outputs: [{ type: 'string' }] },
  {
    type: 'function', name: 'balanceOf', stateMutability: 'view',
    inputs: [{ name: 'a', type: 'address' }], outputs: [{ type: 'uint256' }],
  },
  {
    type: 'function', name: 'ownerOf', stateMutability: 'view',
    inputs: [{ name: 'tokenId', type: 'uint256' }], outputs: [{ type: 'address' }],
  },
  {
    type: 'function', name: 'tokenURI', stateMutability: 'view',
    inputs: [{ name: 'tokenId', type: 'uint256' }], outputs: [{ type: 'string' }],
  },
  {
    type: 'function', name: 'getApproved', stateMutability: 'view',
    inputs: [{ name: 'tokenId', type: 'uint256' }], outputs: [{ type: 'address' }],
  },
  {
    type: 'function', name: 'isApprovedForAll', stateMutability: 'view',
    inputs: [{ name: 'a', type: 'address' }, { name: 'op', type: 'address' }], outputs: [{ type: 'bool' }],
  },
  {
    type: 'function', name: 'approve', stateMutability: 'nonpayable',
    inputs: [{ name: 'to', type: 'address' }, { name: 'tokenId', type: 'uint256' }], outputs: [],
  },
  {
    type: 'function', name: 'setApprovalForAll', stateMutability: 'nonpayable',
    inputs: [{ name: 'operator', type: 'address' }, { name: 'approved', type: 'bool' }], outputs: [],
  },
  {
    type: 'function', name: 'transferFrom', stateMutability: 'nonpayable',
    inputs: [
      { name: 'from', type: 'address' },
      { name: 'to', type: 'address' },
      { name: 'tokenId', type: 'uint256' },
    ],
    outputs: [],
  },
  {
    type: 'function', name: 'safeTransferFrom', stateMutability: 'nonpayable',
    inputs: [
      { name: 'from', type: 'address' },
      { name: 'to', type: 'address' },
      { name: 'tokenId', type: 'uint256' },
    ],
    outputs: [],
  },
  {
    type: 'function', name: 'safeTransferFrom', stateMutability: 'nonpayable',
    inputs: [
      { name: 'from', type: 'address' },
      { name: 'to', type: 'address' },
      { name: 'tokenId', type: 'uint256' },
      { name: 'data', type: 'bytes' },
    ],
    outputs: [],
  },
  {
    type: 'function', name: 'supportsInterface', stateMutability: 'pure',
    inputs: [{ name: 'interfaceId', type: 'bytes4' }], outputs: [{ type: 'bool' }],
  },
  { type: 'function', name: 'totalSupply', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint256' }] },

  // ============ Token records ============
  {
    type: 'function', name: 'expiry', stateMutability: 'view',
    inputs: [{ name: 'tokenId', type: 'uint256' }], outputs: [{ type: 'uint64' }],
  },
  {
    type: 'function', name: 'resolver', stateMutability: 'view',
    inputs: [{ name: 'tokenId', type: 'uint256' }], outputs: [{ type: 'address' }],
  },

  // ============ Primary (reverse registrar) ============
  {
    type: 'function', name: 'primaryOf', stateMutability: 'view',
    inputs: [{ name: 'owner', type: 'address' }], outputs: [{ type: 'uint256' }],
  },
  {
    type: 'function', name: 'setPrimary', stateMutability: 'nonpayable',
    inputs: [{ name: 'id', type: 'bytes4' }], outputs: [],
  },
  { type: 'function', name: 'clearPrimary', stateMutability: 'nonpayable', inputs: [], outputs: [] },
  {
    type: 'function', name: 'setAcceptsReserves', stateMutability: 'nonpayable',
    inputs: [{ name: 'accepts', type: 'bool' }], outputs: [],
  },
  {
    type: 'function', name: 'acceptsReserves', stateMutability: 'view',
    inputs: [{ name: 'account', type: 'address' }], outputs: [{ type: 'bool' }],
  },

  // ============ Registry views ============
  // No overloads: each key type has its own name (`ownerOfId` / `ownerOfNode`, …), so a call can
  // never be resolved to the wrong argument shape. (`expiry` is the one overloaded pair, and it is
  // unambiguous — `uint256` takes a bigint, `bytes4` takes a hex string.)
  {
    type: 'function', name: 'ownerOfNode', stateMutability: 'view',
    inputs: [{ name: 'node', type: 'bytes32' }], outputs: [{ type: 'address' }],
  },
  {
    type: 'function', name: 'ownerOfId', stateMutability: 'view',
    inputs: [{ name: 'id', type: 'bytes4' }], outputs: [{ type: 'address' }],
  },
  {
    type: 'function', name: 'expiry', stateMutability: 'view',
    inputs: [{ name: 'id', type: 'bytes4' }], outputs: [{ type: 'uint64' }],
  },
  {
    type: 'function', name: 'recordExists', stateMutability: 'view',
    inputs: [{ name: 'id', type: 'bytes4' }], outputs: [{ type: 'bool' }],
  },
  {
    type: 'function', name: 'getNode', stateMutability: 'pure',
    inputs: [{ name: 'id', type: 'bytes4' }], outputs: [{ type: 'bytes32' }],
  },
  {
    type: 'function', name: 'resolverOfNode', stateMutability: 'view',
    inputs: [{ name: 'node', type: 'bytes32' }], outputs: [{ type: 'address' }],
  },
  {
    type: 'function', name: 'resolverOfId', stateMutability: 'view',
    inputs: [{ name: 'id', type: 'bytes4' }], outputs: [{ type: 'address' }],
  },
  {
    type: 'function', name: 'setResolverForId', stateMutability: 'nonpayable',
    inputs: [{ name: 'id', type: 'bytes4' }, { name: 'newResolver', type: 'address' }], outputs: [],
  },
  {
    type: 'function', name: 'phase', stateMutability: 'view',
    inputs: [{ name: 'id', type: 'bytes4' }], outputs: [{ type: 'uint8' }],
  },
  {
    type: 'function', name: 'available', stateMutability: 'view',
    inputs: [{ name: 'id', type: 'bytes4' }], outputs: [{ type: 'bool' }],
  },

  // ============ Lifecycle / pricing constants (read them, don't mirror them) ============
  { type: 'function', name: 'GRACE_PERIOD', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint64' }] },
  { type: 'function', name: 'PREMIUM_PERIOD', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint64' }] },
  { type: 'function', name: 'MAX_YEARS', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint8' }] },
  { type: 'function', name: 'REGISTRATION_PERIOD', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'MAX_IDS', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'FEE_FREE_COUNT', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'DEFAULT_TRANSFER_FEE', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint64' }] },
  { type: 'function', name: 'MIN_COMMITMENT_AGE', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'MAX_COMMITMENT_AGE', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'COMMIT_FEE', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'PREMIUM_START', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'PRICE_PER_YEAR', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint256' }] },
  { type: 'function', name: 'TWIN_MULTIPLIER', stateMutability: 'view', inputs: [], outputs: [{ type: 'uint256' }] },

  // ============ Admin / wiring ============
  { type: 'function', name: 'owner', stateMutability: 'view', inputs: [], outputs: [{ type: 'address' }] },
  { type: 'function', name: 'defaultResolver', stateMutability: 'view', inputs: [], outputs: [{ type: 'address' }] },
  {
    type: 'function', name: 'transferOwnership', stateMutability: 'nonpayable',
    inputs: [{ name: 'newOwner', type: 'address' }], outputs: [],
  },
  {
    type: 'function', name: 'setTokenURI', stateMutability: 'nonpayable',
    inputs: [{ name: 'newGenerator', type: 'address' }], outputs: [],
  },

  // ============ Events ============
  {
    type: 'event', name: 'Transfer',
    inputs: [
      { name: 'from', type: 'address', indexed: true },
      { name: 'to', type: 'address', indexed: true },
      { name: 'tokenId', type: 'uint256', indexed: true },
    ],
  },
  {
    type: 'event', name: 'Approval',
    inputs: [
      { name: 'owner', type: 'address', indexed: true },
      { name: 'approved', type: 'address', indexed: true },
      { name: 'tokenId', type: 'uint256', indexed: true },
    ],
  },
  {
    type: 'event', name: 'ApprovalForAll',
    inputs: [
      { name: 'owner', type: 'address', indexed: true },
      { name: 'operator', type: 'address', indexed: true },
      { name: 'approved', type: 'bool', indexed: false },
    ],
  },
  {
    type: 'event', name: 'PrimarySet',
    inputs: [
      { name: 'owner', type: 'address', indexed: true },
      { name: 'tokenId', type: 'uint256', indexed: true },
    ],
  },
  {
    type: 'event', name: 'OwnershipTransferred',
    inputs: [
      { name: 'previousOwner', type: 'address', indexed: true },
      { name: 'newOwner', type: 'address', indexed: true },
    ],
  },
  {
    type: 'event', name: 'DefaultResolverUpdated',
    inputs: [
      { name: 'oldResolver', type: 'address', indexed: true },
      { name: 'newResolver', type: 'address', indexed: true },
    ],
  },
  {
    type: 'event', name: 'TokenURIUpdated',
    inputs: [
      { name: 'oldGenerator', type: 'address', indexed: true },
      { name: 'newGenerator', type: 'address', indexed: true },
    ],
  },
] as const

// ============ Registrar (abstract component — same contract as Proquint) ============
export const REGISTRAR_ABI = [
  {
    type: 'function', name: 'makeCommitment', stateMutability: 'view',
    inputs: [
      { name: 'id', type: 'bytes4' },
      { name: 'secret', type: 'bytes27' },
      { name: 'recipient', type: 'address' },
    ],
    outputs: [{ type: 'bytes32' }],
  },
  {
    type: 'function', name: 'commit', stateMutability: 'payable',
    inputs: [{ name: 'commitment', type: 'bytes32' }], outputs: [],
  },
  {
    type: 'function', name: 'commitments', stateMutability: 'view',
    inputs: [{ name: 'commitment', type: 'bytes32' }], outputs: [{ type: 'uint256' }],
  },
  {
    type: 'function', name: 'register', stateMutability: 'payable',
    inputs: [{ name: 'input', type: 'bytes32' }], outputs: [],
  },
  {
    type: 'function', name: 'registerReserve', stateMutability: 'payable',
    inputs: [{ name: 'input', type: 'bytes32' }, { name: 'to', type: 'address' }], outputs: [],
  },
  {
    type: 'function', name: 'registerPremium', stateMutability: 'payable',
    inputs: [{ name: 'input', type: 'bytes32' }, { name: 'to', type: 'address' }], outputs: [],
  },
  {
    type: 'function', name: 'renew', stateMutability: 'payable',
    inputs: [{ name: 'input', type: 'bytes5' }], outputs: [{ type: 'uint64' }],
  },
  {
    type: 'function', name: 'rejectReserve', stateMutability: 'nonpayable',
    inputs: [{ name: 'id', type: 'bytes4' }], outputs: [],
  },
  {
    type: 'function', name: 'cleanReserve', stateMutability: 'nonpayable',
    inputs: [{ name: 'id', type: 'bytes4' }], outputs: [],
  },
  { type: 'function', name: 'owner', stateMutability: 'view', inputs: [], outputs: [{ type: 'address' }] },
  {
    type: 'function', name: 'transferOwnership', stateMutability: 'nonpayable',
    inputs: [{ name: 'newOwner', type: 'address' }], outputs: [],
  },

  // ============ Events ============
  {
    type: 'event', name: 'Committed',
    inputs: [
      { name: 'commitment', type: 'bytes32', indexed: true },
      { name: 'committer', type: 'address', indexed: true },
    ],
  },
  {
    type: 'event', name: 'Renewed',
    inputs: [
      { name: 'id', type: 'bytes4', indexed: true },
      { name: 'newExpiry', type: 'uint64', indexed: false },
    ],
  },
  {
    type: 'event', name: 'OwnershipTransferred',
    inputs: [
      { name: 'previousOwner', type: 'address', indexed: true },
      { name: 'newOwner', type: 'address', indexed: true },
    ],
  },
] as const
