import { useEffect, useState } from 'react'
import { useParams, useNavigate, Link } from 'react-router-dom'
import { useAccount, useReadContract } from 'wagmi'
import { CONTRACTS, CONSTANTS } from '../../libs/contracts'
import { PROQUINT_ABI } from '../../libs/abi/ERC721ABI'
import { getContractAddress } from '../../libs/config'
import { proquintToBytes4, bytes4ToProquint, isValidCVCVC, calculatePrice, formatPrice } from '../../libs/proquint'
import { useCurrentTime } from '../../hooks/useCurrentTime'
import { useEvents } from '../../hooks/useEvents'
import { useTx } from '../../hooks/useTx'
import { phaseOf, isLive, nameView } from '../../libs/state/lifecycle'
import type { CachedEvent } from '../../libs/eventCache'
import { Identicon } from '../utils/Identicon'
import { ResolverSection } from '../profile/ResolverSection'
import { ProfileActivity } from '../profile/ProfileActivity'
import { ExtendModal } from '../modal/ExtendModal'
import { TransferModal } from '../modal/TransferModal'
import { BurnModal } from '../modal/BurnModal'
import { ClaimFlow } from './ClaimFlow'
import { Knot } from '../shell/Knot'
import { NameMark, LifecycleRail, SpeakIcon, CopyIcon, CheckIcon } from './parts'
import { speak, canSpeak, untilText, type Stage } from '../../libs/names'

const ZERO_ADDRESS = '0x0000000000000000000000000000000000000000'
const short = (a: string) => `${a.slice(0, 6)}…${a.slice(-4)}`

/** Whether an indexed event is about this name: its mint, transfer, burn, renewal or primary. */
function isAbout(e: CachedEvent, id: string): boolean {
  try {
    if (e.type === 'Transfer') return BigInt(e.args.tokenId as string) === BigInt(id)
    if (e.type === 'PrimarySet' || e.type === 'Renewed') return String(e.args.id).toLowerCase() === id.toLowerCase()
  } catch { /* unreadable: leave it out */ }
  return false
}

/** One action on a name: what it does, in a line, and the button that does it. */
function ActionRow({ title, note, label, onClick, primary, busy, disabled }: {
  title: string; note: string; label: string; onClick: () => void; primary?: boolean; busy?: boolean; disabled?: boolean
}) {
  return (
    <div className="act">
      <div className="act-t">
        <b>{title}</b>
        <span>{note}</span>
      </div>
      <button type="button" className={primary ? 'act-go' : 'act-go secondary'} onClick={onClick} disabled={disabled || busy}>{busy ? '…' : label}</button>
    </div>
  )
}

/**
 * The page of one name (/cvcvc-cvcvc). What it holds follows the name's state:
 * free or at premium, it is claimed right here; registered, it shows the owner, where the name is in its
 * life, and what can be done with it (by anyone: renew; by the owner: primary, transfer, burn).
 */
export function NamePage() {
  const { param = '' } = useParams<{ param: string }>()
  const navigate = useNavigate()
  const { address: me } = useAccount()
  const now = Math.floor(useCurrentTime() / 1000)
  const contractSet = getContractAddress() !== ZERO_ADDRESS

  const typed = param.toLowerCase()
  const valid = isValidCVCVC(typed)
  const id = valid ? proquintToBytes4(typed) : undefined
  const name = id ? bytes4ToProquint(id) : typed
  const NAME = name.toLowerCase()
  const tokenId = id ? BigInt(parseInt(id.slice(2), 16)) : undefined

  // one spelling per name: lower case, the smaller half first
  useEffect(() => {
    if (valid && name !== param) navigate(`/${name}`, { replace: true })
  }, [valid, name, param, navigate])

  const read = { address: CONTRACTS.ProquintNFT, abi: PROQUINT_ABI } as const
  const on = !!id && contractSet
  const { data: phaseRaw, refetch: refetchPhase, isError: phaseFailed } = useReadContract({ ...read, functionName: 'phase', args: id ? [id] : undefined, query: { enabled: on, refetchInterval: 6_000 } })
  const phase = phaseOf(phaseRaw) // where the name is in its life: libs/state/lifecycle.ts
  // while a name is held, its expiry and holder are read again with the phase: a dialog can be closed while its
  // transaction is still confirming, and somebody else can extend or be sent the name at any time
  const held = phase === 'active' || phase === 'grace' ? 6_000 : false
  const { data: expiryRaw, refetch: refetchExpiry } = useReadContract({ ...read, functionName: 'expiry', args: id ? [id] : undefined, query: { enabled: on, refetchInterval: held } })
  // `ownerOf` reverts for a slot that was never minted or was burned: that is "no holder", not an error to wait on
  const { data: holder, refetch: refetchHolder, isLoading: holderLoading, isFetching: holderFetching } = useReadContract({ ...read, functionName: 'ownerOf', args: tokenId !== undefined ? [tokenId] : undefined, query: { enabled: on, retry: false, refetchInterval: held } })
  const { data: holderPrimary, refetch: refetchPrimary } = useReadContract({ ...read, functionName: 'primaryOf', args: holder ? [holder] : undefined, query: { enabled: on && !!holder, refetchInterval: held } })

  // a new phase means a new holder or expiry: read them again (ownerOf was "nobody" before a mint)
  useEffect(() => { if (phaseRaw !== undefined) { void refetchHolder(); void refetchExpiry() } }, [phaseRaw, refetchHolder, refetchExpiry])
  // a claim under way keeps its card up until it is done with, even once the name reads as registered
  const [claiming, setClaiming] = useState(false)
  const expiry = expiryRaw ? Number(expiryRaw) : 0
  const live = isLive(phase)
  const isMine = !!(live && holder && me && holder.toLowerCase() === me.toLowerCase())
  const isPrimary = !!(id && holderPrimary && (holderPrimary as string).toLowerCase() === id.toLowerCase())
  const holderPrimaryName = holderPrimary && holderPrimary !== '0x00000000' && !isPrimary ? bytes4ToProquint(holderPrimary as `0x${string}`) : null

  const [modal, setModal] = useState<null | 'renew' | 'transfer' | 'burn'>(null)
  const [copied, setCopied] = useState(false)
  const { events, loading: eventsLoading, lastBlock } = useEvents()

  // setting and clearing the primary: one transaction at a time (libs/state/tx.ts)
  const { writeContract, reset, state: tx, busy } = useTx()
  const txDone = tx.kind === 'success'
  useEffect(() => {
    if (!txDone) return
    void refetchPhase(); void refetchExpiry(); void refetchHolder(); void refetchPrimary()
    reset()
  }, [txDone, refetchPhase, refetchExpiry, refetchHolder, refetchPrimary, reset])

  const setPrimary = () => id && writeContract({ ...read, functionName: 'setPrimary', args: [id] })
  const clearPrimary = () => writeContract({ ...read, functionName: 'clearPrimary' })

  const copyLink = async () => {
    try { await navigator.clipboard.writeText(window.location.href); setCopied(true); setTimeout(() => setCopied(false), 1500) } catch { /* clipboard refused */ }
  }

  const status: { label: string; tone: string } =
    !valid ? { label: 'Not a name', tone: 'bad' }
    : !contractSet ? { label: 'No contract set', tone: 'warn' }
    : phase === undefined ? (phaseFailed ? { label: 'No answer', tone: 'warn' } : { label: 'Checking…', tone: 'mute' })
    : phase === 'free' ? { label: 'Free', tone: 'ok' }
    : phase === 'active' ? { label: isMine ? (isPrimary ? 'Yours · primary' : 'Yours · reserve') : 'Registered', tone: isMine ? 'ok' : 'mute' }
    : phase === 'grace' ? { label: 'Expired · grace', tone: 'warn' }
    : phase === 'premium' ? { label: 'Premium', tone: 'warn' }
    : phase === 'reserved' ? { label: 'Reserved', tone: 'mute' }
    : { label: 'Burned', tone: 'mute' }

  const stage: Stage | null = phase === 'active' || phase === 'grace' || phase === 'premium' ? phase : null
  const premiumOpens = expiry + CONSTANTS.GRACE_PERIOD

  // what the page shows: exactly one view at a time
  const view = nameView({ valid, contractSet, phase, hasHolder: !!holder, holderLoading: holderLoading || holderFetching, claiming, phaseFailed })
  const registered = view === 'registered'
  const who = holder ? (isMine ? 'you' : holderPrimaryName ? holderPrimaryName.toLowerCase() : short(holder)) : ''
  const day = (s: number) => new Date(s * 1000).toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' })
  const sub = !valid ? 'Not a proquint name'
    : registered ? null
    : phase === 'free' ? `Available · ${formatPrice(calculatePrice(1))} ETH per year`
    : phase === 'premium' ? 'Lapsed · open to anyone at a falling premium'
    : phase === 'reserved' ? 'Reserved: both halves are the same'
    : phase === 'burned' ? `Burned · opens again ${day(premiumOpens)}`
    : !contractSet ? 'No contract set' : 'Checking…'
  const nameEvents = id ? events.filter((e) => isAbout(e, id)) : []

  return (
    <div className="container profile" data-view={view} data-phase={phase}>
      <header className="ph card">
        <div className="ph-body">
          <div className="ph-avatar">
            {id && live && holder
              ? <Identicon address={holder} proquintId={id} size={96} />
              : <div className="np-art-empty"><span>{valid ? <>{NAME.slice(0, 5)}<br />{NAME.slice(6)}</> : '?'}</span></div>}
          </div>
          <div className="ph-title">
            <NameMark name={valid ? name : undefined} letters={valid ? undefined : typed.replace(/-/g, '').split('').slice(0, 10)} size="md" />
            <div className="ph-line">
              <span className={`pill ${status.tone}`}><span className="dot" aria-hidden="true" />{status.label}</span>
              {!registered && sub && <span className="ph-sub">{sub}</span>}
            </div>
            {registered && holder && (
              <dl className="ph-meta">
                <div><dt>Holder</dt><dd><Link to={`/${holder}`}>{who}</Link></dd></div>
                <div><dt>{phase === 'grace' ? 'Expired' : 'Expires'}</dt><dd>{day(expiry)}</dd></div>
                <div><dt>Role</dt><dd>{isPrimary ? 'Primary' : 'Reserve'}</dd></div>
              </dl>
            )}
          </div>
          <div className="ph-actions">
            {valid && canSpeak() && <button type="button" className="icon-btn" onClick={() => speak(name)} title="Hear it" aria-label="Hear it said"><SpeakIcon /></button>}
            <button type="button" className="icon-btn" onClick={copyLink} title="Copy link" aria-label="Copy link to this name">{copied ? <CheckIcon /> : <CopyIcon />}</button>
            {registered && <button type="button" className={`ph-btn${phase === 'grace' ? '' : ' secondary'}`} onClick={() => setModal('renew')}>Extend</button>}
          </div>
        </div>
      </header>

      {view === 'invalid' && (
        <div className="card np-card np-empty">
          <p className="np-lead">A name is two halves of five letters: consonant, vowel, consonant, vowel, consonant. Consonants b d f g h j k l m n p r s t v z, vowels a i o u.</p>
          <Link className="np-link" to="/">Search for a name →</Link>
        </div>
      )}
      {view === 'unconfigured' && (
        <div className="card np-card np-empty"><p className="np-lead">Point the app at a deployment in Settings to see who holds {NAME} or to register it.</p></div>
      )}
      {view === 'checking' && <div className="card np-card np-empty"><Knot size={112} /></div>}
      {view === 'reserved' && (
        <div className="card np-card np-empty"><p className="np-lead">Names whose two halves are the same are kept out of the namespace, so nobody can register {NAME}.</p></div>
      )}
      {view === 'burned' && (
        <div className="card np-card np-empty"><p className="np-lead">Its holder burned it for a refund. It opens to anyone at a premium in {untilText(premiumOpens, now)}.</p></div>
      )}

      {view === 'unknown' && (
        <div className="card np-card np-empty">
          <p className="np-lead">{phase === undefined ? `Could not read ${NAME} from the contract. Check the connection and the contract address in Settings.` : `Could not read who holds ${NAME}.`}</p>
          <button type="button" className="secondary" onClick={() => { void refetchPhase(); void refetchHolder() }}>Try again</button>
        </div>
      )}

      {view === 'claim' && id && <ClaimFlow name={name} onEngaged={setClaiming} />}

      {view === 'registered' && id && holder && (
        <>
            <div className="tab-grid">
              <section className="card np-sec">
                <h2 className="np-h">Expiry</h2>
                <dl className="tiles">
                  <div><dt>{phase === 'grace' ? 'Renewable for' : 'Time left'}</dt><dd>{phase === 'grace' ? untilText(expiry + CONSTANTS.GRACE_PERIOD, now) : untilText(expiry, now)}</dd></div>
                  <div><dt>ID</dt><dd className="mono">{id}</dd></div>
                  <div><dt>Token</dt><dd className="mono">#{tokenId?.toString()}</dd></div>
                  <div><dt>Grace ends</dt><dd>{day(expiry + CONSTANTS.GRACE_PERIOD)}</dd></div>
                </dl>
                <p className="np-note">{phase === 'grace'
                  ? (isMine ? 'It has expired. Extend it before grace ends to keep it.' : 'It has expired. Anyone can extend it for its holder until grace ends.')
                  : 'Anyone can extend a name. Extending a year at a time costs the least.'}</p>
              </section>
              <section className="card np-sec">
                <h2 className="np-h">Life of this name</h2>
                <LifecycleRail expiry={expiry} now={now} stage={stage ?? "active"} />
              </section>
            </div>
            <section className="card np-sec">
              <h2 className="np-h">Ownership</h2>
              <Link to={`/${holder}`} className="owner">
                <Identicon address={holder} proquintId={(holderPrimary as `0x${string}` | undefined) ?? id} size={44} />
                <span className="owner-t">
                  <span className="owner-k">Holder</span>
                  <span className="owner-v">{isMine ? 'You' : holderPrimaryName ? holderPrimaryName.toLowerCase() : short(holder)}{isMine && holderPrimaryName ? <i> · {holderPrimaryName.toLowerCase()}</i> : null}</span>
                </span>
                <span className="owner-r">{short(holder)} →</span>
              </Link>
              {isMine && (phase === 'active' || isPrimary) ? (
                <div className="acts">
                  {!isPrimary && <ActionRow primary title="Make it your primary" note="Your primary is the name your address goes by. Setting this one replaces the current one." label="Set primary" onClick={setPrimary} busy={busy} />}
                  {!isPrimary && <ActionRow title="Transfer" note="Send it to another address. It arrives with 7 days less on it, more if they hold 12 names or over." label="Transfer" onClick={() => setModal('transfer')} />}
                  {isPrimary && <ActionRow title="Clear primary" note={phase === 'active' ? 'A primary cannot be sent. Clear it to make it a reserve you can transfer.' : 'Clear it so that another name can become your primary.'} label="Clear" onClick={clearPrimary} busy={busy} />}
                  {!isPrimary && <ActionRow title="Burn" note="Give it up for a refund of its unused days, at least 30." label="Burn" onClick={() => setModal('burn')} />}
                </div>
              ) : (
                <p className="np-note">{isMine ? 'Extend it to transfer, burn or make it primary again.' : 'Only its holder can transfer it, burn it or make it their primary.'}</p>
              )}
              {tx.kind === 'failed' && <p className="np-note bad" role="alert">{tx.message}</p>}
            </section>
            <section className="card np-sec"><h2 className="np-h">Records</h2><ResolverSection nameId={id} isOwner={isMine && phase === 'active'} /></section>
          {me && (
            <ProfileActivity events={nameEvents} loading={eventsLoading} lastBlock={lastBlock} scope="Your transactions with this name." />
          )}
        </>
      )}

      {id && (
        <>
          <ExtendModal open={modal === 'renew'} onClose={() => { setModal(null); void refetchExpiry(); void refetchPhase() }} nameId={id} currentExpiry={expiryRaw} />
          <TransferModal open={modal === 'transfer'} onClose={() => { setModal(null); void refetchHolder() }} nameId={id} proquintName={NAME} expiryTimestamp={expiryRaw} onBurnRequest={() => setModal('burn')} />
          <BurnModal open={modal === 'burn'} onClose={() => { setModal(null); void refetchPhase(); void refetchHolder() }} nameId={id} proquintName={NAME} />
        </>
      )}
    </div>
  )
}
