import { LoadingState } from '../utils/LoadingState'
import { useCurrentTime } from '../../hooks/useCurrentTime'

interface OwnedNameLike {
  id: string
  proquint: string
  expiry: bigint | number
  isPrimary: boolean
}

interface OwnedNamesSectionProps {
  items: OwnedNameLike[]
  loading: boolean
  onItemClick: (proquint: string) => void
}

/**
 * All names owned by an address — primary flagged, reserves listed with expiry.
 */
export function OwnedNamesSection({ items, loading, onItemClick }: OwnedNamesSectionProps) {
  const now = Math.floor(useCurrentTime() / 1000)
  if (items.length === 0 && !loading) return null

  return (
    <div className="card">
      <h3 style={{ fontSize: '1.05rem', fontWeight: 600, marginBottom: '0.75rem' }}>
        Owned Names
        {loading && <span style={{ fontSize: '0.8rem', color: 'var(--text-dim)', fontWeight: 400, marginLeft: '0.5rem' }}>loading...</span>}
      </h3>

      {items.length === 0 && !loading && (
        <div style={{ textAlign: 'center', padding: '1.25rem', color: 'var(--text-dim)', backgroundColor: 'var(--bg)', borderRadius: '6px' }}>
          No names found
        </div>
      )}

      {loading && items.length === 0 && (
        <LoadingState message="Loading names…" compact />
      )}

      {items.length > 0 && (
        <div style={{ overflowX: 'auto', border: '1px solid var(--border)', borderRadius: '6px' }}>
          <table className="compact-table" style={{ width: '100%', borderCollapse: 'collapse', tableLayout: 'auto' }}>
            <thead>
              <tr style={{ background: 'var(--bg)' }}>
                <th style={{ textAlign: 'left', padding: '0.55rem 0.6rem', color: 'var(--text-dim)', fontSize: '0.72rem' }}>Name</th>
                <th style={{ textAlign: 'left', padding: '0.55rem 0.6rem', color: 'var(--text-dim)', fontSize: '0.72rem' }}>Expiry</th>
                <th style={{ textAlign: 'left', padding: '0.55rem 0.6rem', color: 'var(--text-dim)', fontSize: '0.72rem' }}>Status</th>
              </tr>
            </thead>
            <tbody>
              {items.map((item) => {
                const expiry = Number(item.expiry)
                const isExpired = expiry > 0 && expiry <= now
                const expiryLabel = expiry > 0
                  ? new Date(expiry * 1000).toLocaleDateString('en-US', {
                      month: 'short',
                      day: 'numeric',
                      year: 'numeric',
                    })
                  : '—'

                return (
                  <tr key={item.id} style={{ borderTop: '1px solid var(--border)' }}>
                    <td data-label="Name" style={{ padding: '0.5rem 0.6rem' }}>
                      <button
                        onClick={() => onItemClick(item.proquint)}
                        style={{
                          border: 'none',
                          background: 'transparent',
                          padding: 0,
                          margin: 0,
                          color: 'var(--accent)',
                          textDecoration: 'underline',
                          textUnderlineOffset: '2px',
                          fontFamily: "'SF Mono', 'Monaco', monospace",
                          fontSize: '0.82rem',
                          minHeight: 'auto',
                          textTransform: 'uppercase',
                        }}
                      >
                        {item.proquint}
                      </button>
                    </td>
                    <td data-label="Expiry" style={{ padding: '0.5rem 0.6rem', fontSize: '0.75rem', color: isExpired ? 'var(--danger)' : 'var(--text-dim)' }}>
                      {expiryLabel}
                    </td>
                    <td data-label="Status" style={{ padding: '0.5rem 0.6rem', fontSize: '0.75rem', color: item.isPrimary ? 'var(--success)' : isExpired ? 'var(--danger)' : 'var(--text-dim)', fontWeight: item.isPrimary ? 600 : 400 }}>
                      {item.isPrimary ? 'Primary' : isExpired ? 'Expired' : 'Reserve'}
                    </td>
                  </tr>
                )
              })}
            </tbody>
          </table>
        </div>
      )}
    </div>
  )
}
