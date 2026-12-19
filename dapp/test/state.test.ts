// The state tables, checked without a browser:  npm test
// (Node runs TypeScript directly; the modules under src/libs/state import nothing.)
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { PHASES, phaseOf, isLive, isClaimable, nameView } from '../src/libs/state/lifecycle.ts'
import { txState, txBusy, txFailText } from '../src/libs/state/tx.ts'
import { claimStage, type ClaimStep } from '../src/libs/state/claim.ts'
import { WORDS, wordPair, wordStarting } from '../src/libs/words.ts'

test('phase: the contract\'s numbers, in its order', () => {
  assert.deepEqual([...PHASES], ['free', 'active', 'grace', 'premium', 'reserved', 'burned'])
  assert.equal(phaseOf(0n), 'free')
  assert.equal(phaseOf(3), 'premium')
  assert.equal(phaseOf(5n), 'burned')
  assert.equal(phaseOf(undefined), undefined, 'a read still out is not a phase')
  assert.equal(phaseOf(9), undefined)
  assert.deepEqual(PHASES.filter(isLive), ['active', 'grace'])
  assert.deepEqual(PHASES.filter(isClaimable), ['free', 'premium'])
})

test('name page: every combination shows exactly one view', () => {
  const base = { valid: true, contractSet: true, phase: 'free' as const, hasHolder: false, holderLoading: false, claiming: false }
  assert.equal(nameView({ ...base, valid: false }), 'invalid')
  assert.equal(nameView({ ...base, contractSet: false }), 'unconfigured')
  assert.equal(nameView({ ...base, phase: undefined }), 'checking')
  assert.equal(nameView(base), 'claim')
  assert.equal(nameView({ ...base, phase: 'premium' }), 'claim')
  assert.equal(nameView({ ...base, phase: 'reserved' }), 'reserved')
  assert.equal(nameView({ ...base, phase: 'burned' }), 'burned')
  assert.equal(nameView({ ...base, phase: 'active', hasHolder: true }), 'registered')
  assert.equal(nameView({ ...base, phase: 'grace', hasHolder: true }), 'registered')
  assert.equal(nameView({ ...base, phase: 'active', holderLoading: true }), 'checking', 'held, holder not read yet')
  assert.equal(nameView({ ...base, phase: 'active' }), 'unknown')
  assert.equal(nameView({ ...base, phase: undefined }), 'checking')
  assert.equal(nameView({ ...base, phase: undefined, phaseFailed: true }), 'unknown', 'a failed read is not waited on for ever')
  assert.equal(nameView({ ...base, phase: 'active', hasHolder: true, claiming: true }), 'claim', 'a claim keeps its card once the name reads as held')
  for (const valid of [true, false]) for (const contractSet of [true, false]) for (const claiming of [true, false])
    for (const hasHolder of [true, false]) for (const holderLoading of [true, false]) for (const phase of [undefined, ...PHASES])
      assert.ok(nameView({ valid, contractSet, claiming, hasHolder, holderLoading, phase }))
})

test('transaction: five states, and failure always ends the wait', () => {
  const none = { isPending: false, hash: undefined, isSuccess: false }
  assert.deepEqual(txState(none), { kind: 'idle' })
  assert.deepEqual(txState({ ...none, isPending: true }), { kind: 'wallet' })
  assert.deepEqual(txState({ ...none, hash: '0xabc' }), { kind: 'confirming', hash: '0xabc' })
  assert.deepEqual(txState({ ...none, hash: '0xabc', isSuccess: true }), { kind: 'success', hash: '0xabc' })

  const rejected = txState({ ...none, writeError: { name: 'UserRejectedRequestError', message: 'User rejected the request.' } })
  assert.equal(rejected.kind, 'failed')
  assert.equal(rejected.kind === 'failed' && rejected.reason, 'rejected')
  const denied = txState({ ...none, writeError: { message: 'MetaMask Tx Signature: User denied transaction signature.' } })
  assert.equal(denied.kind === 'failed' && denied.reason, 'rejected')

  const unsent = txState({ ...none, writeError: { shortMessage: 'insufficient funds for gas' } })
  assert.equal(unsent.kind === 'failed' && unsent.reason, 'error')
  assert.match(unsent.kind === 'failed' ? unsent.message : '', /insufficient funds/)

  const reverted = txState({ ...none, hash: '0xabc', receiptError: { shortMessage: 'execution reverted: PrimaryLocked' } })
  assert.equal(reverted.kind === 'failed' && reverted.reason, 'reverted')
  assert.match(reverted.kind === 'failed' ? reverted.message : '', /PrimaryLocked/)

  // cancelled or replaced in the wallet: a receipt exists, but not for this call
  const swapped = txState({ ...none, hash: '0xabc', isSuccess: true, replaced: true })
  assert.equal(swapped.kind === 'failed' && swapped.reason, 'replaced')
  // the receipt could not be read: unknown, never "failed on-chain"
  const lost = txState({ ...none, hash: '0xabc', receiptError: { name: 'HttpRequestError', shortMessage: 'HTTP request failed.' } })
  assert.equal(lost.kind === 'failed' && lost.reason, 'unconfirmed')
  assert.doesNotMatch(lost.kind === 'failed' ? lost.message : '', /failed on-chain/)
  // the wallet is on another network: said in those words
  const elsewhere = txState({ ...none, writeError: { name: 'ChainMismatchError', shortMessage: 'The current chain of the wallet (id: 1) does not match the target chain for the transaction (id: 31337 – Anvil).' } })
  assert.match(elsewhere.kind === 'failed' ? elsewhere.message : '', /another network/)

  // a new attempt after a failure: the wallet question wins over the old error
  assert.deepEqual(txState({ ...none, isPending: true, writeError: { message: 'User rejected' } }), { kind: 'wallet' })

  // busy is exactly wallet and confirming: a failed or finished transaction never holds a dialog shut
  assert.deepEqual([txState(none), txState({ ...none, isPending: true }), txState({ ...none, hash: '0x1' }), txState({ ...none, hash: '0x1', isSuccess: true }), reverted, rejected].map(txBusy),
    [false, true, true, false, false, false])
  assert.equal(txFailText('rejected', null), 'Cancelled in your wallet. Nothing was sent.')
  assert.ok(txFailText('reverted', null).length > 0)
  assert.ok(txFailText('error', {}).length > 0)
})

test('claim: one stage for every combination, and the path through it', () => {
  const at = (step: ClaimStep, over: Partial<Parameters<typeof claimStage>[0]> = {}) =>
    claimStage({ step, pendingElsewhere: false, hasWallet: true, availabilityLoading: false, isMining: false, isPending: false, isConfirming: false, isSuccess: false, timeLeft: 0, ...over })

  // the happy path, in order
  assert.equal(at('setup', { hasWallet: false }), 'connect')
  assert.equal(at('setup', { availabilityLoading: true }), 'checking')
  assert.equal(at('setup'), 'choose')
  assert.equal(at('setup', { isMining: true }), 'mining')
  assert.equal(at('commit', { isPending: true }), 'reserve-wallet')
  assert.equal(at('commit'), 'reserve-sending')
  assert.equal(at('commit', { isConfirming: true }), 'reserve-confirming')
  assert.equal(at('wait', { timeLeft: 25 }), 'waiting')
  assert.equal(at('wait', { timeLeft: 0 }), 'ready')
  assert.equal(at('register', { isPending: true }), 'claim-wallet')
  assert.equal(at('register', { isConfirming: true }), 'claim-confirming')
  assert.equal(at('register', { isSuccess: true }), 'done')

  // the side doors
  assert.equal(at('setup', { pendingElsewhere: true }), 'elsewhere')
  assert.equal(at('wait', { pendingElsewhere: true, timeLeft: 5 }), 'waiting', 'only the choosing step yields to another reservation')
  assert.equal(at('commit', { isSuccess: true }), 'reserve-sending', 'a mined reservation is not "done": the block is still being read')
  assert.equal(at('setup', { hasWallet: false, isMining: true }), 'connect')

  for (const step of ['setup', 'commit', 'wait', 'register'] as const) for (const a of [true, false]) for (const b of [true, false])
    for (const c of [true, false]) for (const d of [true, false]) for (const e of [true, false]) for (const f of [true, false]) for (const t of [0, 7])
      assert.ok(claimStage({ step, pendingElsewhere: a, hasWallet: b, availabilityLoading: c, isMining: d, isPending: e, isConfirming: f, isSuccess: a !== f, timeLeft: t }))
})

test('example words: every one is half a name, and a pair is two different ones', () => {
  const half = /^[bdfghjklmnprstvz][aiou][bdfghjklmnprstvz][aiou][bdfghjklmnprstvz]$/
  for (const w of WORDS) assert.match(w, half, `${w} is not consonant-vowel-consonant-vowel-consonant in the proquint alphabet`)
  assert.equal(new Set(WORDS).size, WORDS.length, 'no word twice')
  for (let i = 0; i < 500; i++) {
    const [a, b] = wordPair().split('-')
    assert.match(a, half); assert.match(b, half); assert.notEqual(a, b, 'never a twin')
  }
  assert.equal(wordStarting('robo'), 'robot')
  assert.equal(wordStarting('robot', 'robot'), undefined)
  assert.equal(wordStarting('zz'), undefined)
})

test('search: what a query is read as, and nothing that could leave the site', async () => {
  const { readQuery } = await import('../src/libs/search.ts')
  assert.equal(readQuery('').kind, 'empty')
  assert.deepEqual(readQuery(' Zonal-Mogul '), { kind: 'name', letters: 'zonalmogul' })
  assert.equal(readQuery('0x12345678').kind, 'id')
  assert.equal(readQuery('0x70997970C51812dc3A010C7d01b50e0d17dc79C8').kind, 'address')
  assert.equal(readQuery('vitalik.eth').kind, 'address')
  // a backslash is a slash to a browser, and a percent sign can hide one: neither is part of an ENS name here
  for (const q of ['\\evil.example\\x.eth', '/evil.example/x.eth', '%5cevil.example%5cx.eth', 'a b.eth', 'x?y.eth', 'x#y.eth'])
    assert.equal(readQuery(q).kind, 'other', q)
})
