import { useNavigate } from 'react-router-dom'
import { type CachedEvent } from '../../libs/eventCache'
import { bytes4ToProquint } from '../../libs/proquint'
import { explorerTxUrl } from '../../libs/config'

interface ProfileActivityProps {
  events: CachedEvent[]
  loading: boolean
  lastBlock: number
  /** Explains whose logs this is; the indexer is connected-wallet scoped, not name-wide. */
  scope?: string
}

const ZERO_ADDR = '0x0000000000000000000000000000000000000000'

function shortAddr(addr: string): string {
  if (!addr || addr.length < 10) return addr
  return `${addr.slice(0, 6)}…${addr.slice(-4)}`
}

/** Convert a tokenId (decimal string) or bytes4 id (hex string) to a proquint name. */
function toPqName(raw: string): string | null {
  try {
    const hex = `0x${BigInt(raw).toString(16).padStart(8, '0')}` as `0x${string}`
    return bytes4ToProquint(hex).toLowerCase()
  } catch {
    return null
  }
}

function describeEvent(e: CachedEvent): { label: string; proquintName: string | null; extra: string | null; color: string } {
  switch (e.type) {
    case 'Transfer': {
      const from = (e.args.from as string || '').toLowerCase()
      const to = (e.args.to as string || '').toLowerCase()
      const name = toPqName(e.args.tokenId as string || '0')
      if (from === ZERO_ADDR) return { label: 'Registered', proquintName: name, extra: null, color: 'ok' }
      if (to === ZERO_ADDR) return { label: 'Burned', proquintName: name, extra: null, color: 'bad' }
      return { label: 'Transferred', proquintName: name, extra: `${shortAddr(from)} → ${shortAddr(to)}`, color: 'go' }
    }
    case 'PrimarySet': {
      const id = e.args.id as string || '0x00000000'
      if (id === '0x00000000') return { label: 'Primary cleared', proquintName: null, extra: null, color: '' }
      return { label: 'Set as primary', proquintName: toPqName(id), extra: null, color: 'ok' }
    }
    case 'Renewed': {
      const id = e.args.id as string || '0x00000000'
      return { label: 'Extended', proquintName: toPqName(id), extra: null, color: 'ok' }
    }
    case 'Committed': {
      const commitment = e.args.commitment as string || ''
      return { label: 'Reserved', proquintName: null, extra: commitment ? shortAddr(commitment) : null, color: '' }
    }
    default:
      return { label: e.type, proquintName: null, extra: null, color: '' }
  }
}

export function ProfileActivity({ events, loading, lastBlock, scope }: ProfileActivityProps) {
  const navigate = useNavigate()
  const recentEvents = [...events].reverse().slice(0, 50)

  return (
    <div className="card feed">
      <div className="feed-h">
        <h2 className="np-h">Activity{loading && <span className="feed-sync">syncing…</span>}</h2>
        {lastBlock > 0 && <span className="feed-block">to block {lastBlock.toLocaleString()}</span>}
      </div>
      {scope && <p className="feed-scope">{scope}</p>}

      {recentEvents.length === 0 && !loading && <p className="feed-none">Nothing yet.</p>}

      {recentEvents.length > 0 && (
        <ul className="feed-list">
          {recentEvents.map((e, idx) => {
            const { label, proquintName, extra, color } = describeEvent(e)
            const dateStr = new Date(e.timestamp * 1000).toLocaleString('en-US', { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' })
            const txUrl = explorerTxUrl(e.transactionHash)
            return (
              <li key={`${e.transactionHash}-${e.logIndex}-${idx}`} className="feed-row">
                <span className={`feed-dot ${color}`} aria-hidden="true" />
                <span className="feed-what">
                  <b>{label}</b>
                  {proquintName && (
                    <button type="button" className="feed-name" onClick={() => navigate(`/${proquintName.toLowerCase()}`)}>{proquintName}</button>
                  )}
                  {extra && <span className="feed-extra">{extra}</span>}
                </span>
                <span className="feed-when">
                  {txUrl
                    ? <a href={txUrl} target="_blank" rel="noopener noreferrer">{dateStr} ↗</a>
                    : <span title={e.transactionHash}>{dateStr}</span>}
                  <span className="feed-bn">#{e.blockNumber.toLocaleString()}</span>
                </span>
              </li>
            )
          })}
        </ul>
      )}
    </div>
  )
}
