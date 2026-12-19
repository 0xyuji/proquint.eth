import { useEffect, useMemo, useState } from 'react'
import { useParams, Link } from 'react-router-dom'
import { useAccount, useReadContract, usePublicClient } from 'wagmi'
import { useConnectModal } from '@rainbow-me/rainbowkit'
import { createPublicClient, http, isAddress } from 'viem'
import { normalize } from 'viem/ens'
import { mainnet } from 'wagmi/chains'
import { CONTRACTS, CONSTANTS } from '../../libs/contracts'
import { PROQUINT_ABI } from '../../libs/abi/ERC721ABI'
import { getContractAddress } from '../../libs/config'
import { bytes4ToProquint } from '../../libs/proquint'
import { useOwnedNames } from '../../hooks/useOwnedNames'
import { useCurrentTime } from '../../hooks/useCurrentTime'
import { useEvents } from '../../hooks/useEvents'
import { Identicon } from '../utils/Identicon'
import { ProfileActivity } from '../profile/ProfileActivity'
import { ExtendModal } from '../modal/ExtendModal'
import { Knot } from '../shell/Knot'
import { NameMark, CopyIcon, CheckIcon } from './parts'
import { untilText } from '../../libs/names'

const ZERO_ADDRESS = '0x0000000000000000000000000000000000000000'

/**
 * An address and the names it holds: the primary it goes by at the top, then all its names with the time each
 * has left, soonest to expire first (or A–Z). /profile is the connected wallet's own.
 */
export function AddressPage({ mine = false }: { mine?: boolean }) {
  const { param = '' } = useParams<{ param: string }>()
  const { address: me } = useAccount()
  const { openConnectModal } = useConnectModal()
  const now = Math.floor(useCurrentTime() / 1000)
  const contractSet = getContractAddress() !== ZERO_ADDRESS

  // the ENS lookup's answer, kept with the name it answers, so a new name reads as still resolving
  const [ens, setEns] = useState<{ name: string; address: `0x${string}` | null } | null>(null)
  const isEns = !mine && param.toLowerCase().endsWith('.eth')
  const resolving = isEns && ens?.name !== param
  const ensAddress = isEns && ens?.name === param ? ens.address : null
  const mainnetClient = useMemo(() => createPublicClient({ chain: mainnet, transport: http() }), [])

  useEffect(() => {
    if (!isEns) return
    let cancelled = false
    // normalize() throws on names ENS does not allow (foo!.eth): that is "not found", not a crash
    Promise.resolve().then(() => mainnetClient.getEnsAddress({ name: normalize(param) }))
      .then((a) => { if (!cancelled) setEns({ name: param, address: a ?? null }) })
      .catch(() => { if (!cancelled) setEns({ name: param, address: null }) })
    return () => { cancelled = true }
  }, [isEns, param, mainnetClient])

  // an address in the URL is read in lower case: a hand-typed one in capitals, or with a wrong checksum, is still that address
  const target: `0x${string}` | undefined = mine ? me : isAddress(param, { strict: false }) ? (param.toLowerCase() as `0x${string}`) : ensAddress ?? undefined
  const isMe = !!(target && me && target.toLowerCase() === me.toLowerCase())

  const { data: primaryRaw } = useReadContract({
    address: CONTRACTS.ProquintNFT, abi: PROQUINT_ABI, functionName: 'primaryOf',
    args: target ? [target] : undefined, query: { enabled: !!target && contractSet },
  })
  const primaryId = primaryRaw && primaryRaw !== '0x00000000' ? (primaryRaw as `0x${string}`) : undefined
  const { items, loading, error: namesError } = useOwnedNames(contractSet ? target : undefined)
  // the count the list is built from (the same read the hook makes): until it is in, nothing is known yet
  // (the zero address holds nothing and the contract refuses to count for it: not a failure)
  const isZero = target?.toLowerCase() === ZERO_ADDRESS
  const { data: held, isError: heldFailed } = useReadContract({
    address: CONTRACTS.ProquintNFT, abi: PROQUINT_ABI, functionName: 'balanceOf',
    args: target ? [target] : undefined, query: { enabled: !!target && contractSet && !isZero },
  })
  // the address the list has finished loading for: a count above zero with an empty list after that
  // means the list could not be built, not that it is still coming
  const [prevLoading, setPrevLoading] = useState(loading)
  const [loadedFor, setLoadedFor] = useState<string | null>(null)
  if (prevLoading !== loading) { // noted as it renders, the way React asks for state that follows a value
    setPrevLoading(loading)
    if (!loading) setLoadedFor(target ?? null)
  }
  const cameUpEmpty = !!target && loadedFor === target && !loading && items.length === 0 && Number(held ?? 0) > 0
  const failed = !!namesError || heldFailed || cameUpEmpty
  const looking = !failed && !isZero && items.length === 0 && (loading || (!!target && (held === undefined || Number(held) > 0)))
  const { events, loading: eventsLoading, lastBlock } = useEvents()

  const [show, setShow] = useState<'all' | 'primary' | 'reserves'>('all')
  const [sort, setSort] = useState<'expiry' | 'name'>('expiry')
  const [extend, setExtend] = useState<{ id: `0x${string}`; expiry: bigint } | null>(null)
  // the list is read once per address: after extending a name, read that one's expiry again and show it
  const publicClient = usePublicClient()
  const [fresh, setFresh] = useState<Record<string, bigint>>({})
  // names the Extend dialog was opened for: read now and every few seconds after, because the dialog can be
  // closed while its transaction is still confirming. The stored expiry (by token id), as the list itself reads.
  const [touched, setTouched] = useState<`0x${string}`[]>([])
  useEffect(() => {
    if (!publicClient || touched.length === 0) return
    let cancelled = false
    const readAll = () => touched.forEach((id) => {
      publicClient.readContract({ address: CONTRACTS.ProquintNFT, abi: PROQUINT_ABI, functionName: 'expiry', args: [BigInt(id)] })
        .then((e) => { if (!cancelled) setFresh((f) => (f[id] === e ? f : { ...f, [id]: e as bigint })) })
        .catch(() => {})
    })
    readAll()
    const every = setInterval(readAll, 6_000)
    return () => { cancelled = true; clearInterval(every) }
  }, [publicClient, touched])
  const closeExtend = () => {
    const id = extend?.id
    setExtend(null)
    if (id) setTouched((t) => (t.includes(id) ? [...t] : [...t, id])) // a new list either way: read again now
  }
  const names = items
    .filter((n) => show === 'all' || (show === 'primary' ? n.isPrimary : !n.isPrimary))
    .sort((a, b) => sort === 'name' ? a.proquint.localeCompare(b.proquint) : Number(a.expiry - b.expiry))

  const [copied, setCopied] = useState(false)
  const copy = async () => {
    if (!target) return
    try { await navigator.clipboard.writeText(target); setCopied(true); setTimeout(() => setCopied(false), 1500) } catch { /* refused */ }
  }

  if (mine && !me) {
    return (
      <div className="container namepage">
        <div className="card np-card np-empty">
          <p className="np-title">Your names</p>
          <p className="np-lead">Connect a wallet to see the names it holds.</p>
          <button type="button" className="claim-go" onClick={() => openConnectModal?.()}>Connect a wallet</button>
        </div>
      </div>
    )
  }

  if (!target) {
    return (
      <div className="container namepage">
        <div className="card np-card np-empty">
          {resolving ? <Knot size={112} /> : (
            <>
              <p className="np-title">Address not found</p>
              <p className="np-lead">{isEns ? `${param} does not resolve to an address.` : `${param} is not a name, an ID or an address.`}</p>
              <Link className="np-link" to="/">Search →</Link>
            </>
          )}
        </div>
      </div>
    )
  }

  const primaryName = primaryId ? bytes4ToProquint(primaryId) : null
  return (
    <div className="container profile">
      <header className="ph card">
        <div className="ph-body">
          <div className="ph-avatar"><Identicon address={target} proquintId={primaryId} size={96} /></div>
          <div className="ph-title">
            {primaryName
              ? <Link to={`/${primaryName}`} className="ap-primary"><NameMark name={primaryName} size="md" /></Link>
              : <p className="ap-noprimary">{isMe ? 'No primary name yet' : 'No primary name'}</p>}
            <div className="ph-line">
              {isEns && <span className="pill">{param}</span>}
              <code className="ph-addr">{target}</code>
            </div>
          </div>
          <div className="ph-actions">
            <button type="button" className="icon-btn" onClick={copy} title="Copy address" aria-label="Copy address">{copied ? <CheckIcon /> : <CopyIcon />}</button>
          </div>
        </div>
      </header>

      <section className="card np-sec">
        <div className="list-bar">
          <h2 className="np-h">{isMe ? 'Your names' : 'Names'}{items.length > 0 && <span className="np-count">{items.length}</span>}</h2>
          {items.length > 1 && (
            <div className="list-tools">
              <div className="seg seg-sm" role="radiogroup" aria-label="Show">
                {(['all', 'primary', 'reserves'] as const).map((k) => (
                  <button key={k} type="button" role="radio" aria-checked={show === k} className={show === k ? 'on' : ''} onClick={() => setShow(k)}>{k[0].toUpperCase() + k.slice(1)}</button>
                ))}
              </div>
              <div className="seg seg-sm" role="radiogroup" aria-label="Sort by">
                <button type="button" role="radio" aria-checked={sort === 'expiry'} className={sort === 'expiry' ? 'on' : ''} onClick={() => setSort('expiry')}>Expiry</button>
                <button type="button" role="radio" aria-checked={sort === 'name'} className={sort === 'name' ? 'on' : ''} onClick={() => setSort('name')}>A–Z</button>
              </div>
            </div>
          )}
        </div>
        {!contractSet ? (
          <p className="np-lead">No contract set. Choose a deployment in Settings.</p>
        ) : looking ? (
          <div className="np-empty"><Knot size={112} /></div>
        ) : failed && items.length === 0 ? (
          <div className="ap-none"><p className="np-lead">Could not load {isMe ? 'your' : 'this address’s'} names. Check the connection in Settings and reload.</p></div>
        ) : items.length === 0 ? (
          <div className="ap-none">
            <p className="np-lead">{isMe ? 'You hold no names yet.' : 'This address holds no names.'}</p>
            {isMe && <Link className="np-link" to="/">Find one →</Link>}
          </div>
        ) : (
          <ul className="ap-list">
            {names.length === 0 && <li className="ap-none"><p className="np-lead">{show === 'primary' ? 'No primary name is set.' : 'No reserve names.'}</p></li>}
            {names.map((n) => {
              const expiry = fresh[n.id] ?? n.expiry
              const exp = Number(expiry)
              const left = exp - now
              const lapsed = left <= 0
              const soon = !lapsed && left < 30 * 86400
              return (
                <li key={n.id} className="ap-row">
                  <Identicon address={target} proquintId={n.id} size={40} />
                  <Link to={`/${n.proquint.toLowerCase()}`} className="ap-name">{n.proquint.toLowerCase()}</Link>
                  <span className={`pill ${n.isPrimary ? 'ok' : ''}`}>{n.isPrimary && <span className="dot" aria-hidden="true" />}{n.isPrimary ? 'Primary' : 'Reserve'}</span>
                  <span className={`ap-exp${lapsed ? ' lapsed' : soon ? ' soon' : ''}`}>
                    {lapsed ? (now >= exp + CONSTANTS.GRACE_PERIOD ? 'Expired' : `Expired · grace ends in ${untilText(exp + CONSTANTS.GRACE_PERIOD, now)}`) : `Expires in ${untilText(exp, now)}`}
                    <i>{new Date(exp * 1000).toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' })}</i>
                  </span>
                  <button type="button" className={`ap-ext${lapsed || soon ? '' : ' secondary'}`} onClick={() => setExtend({ id: n.id, expiry })}>Extend</button>
                </li>
              )
            })}
          </ul>
        )}
      </section>

      {isMe && <ProfileActivity events={events} loading={eventsLoading} lastBlock={lastBlock} scope="Your transactions with this contract." />}

      {extend && <ExtendModal open onClose={closeExtend} nameId={extend.id} currentExpiry={extend.expiry} />}
    </div>
  )
}
