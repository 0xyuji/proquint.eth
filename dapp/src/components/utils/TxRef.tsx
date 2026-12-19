import { explorerTxUrl } from '../../libs/config'

/**
 * A transaction: a link to the explorer when one is configured, and its hash in short when none is
 * (a local chain has no explorer). The full hash is its title.
 */
export function TxRef({ hash, label = 'Transaction', className }: { hash?: string | null; label?: string; className?: string }) {
  if (!hash) return null
  const url = explorerTxUrl(hash)
  if (url) return <a className={className} href={url} target="_blank" rel="noopener noreferrer">{label} ↗</a>
  return <span className="tx-hash" title={hash}>{hash.slice(0, 10)}…{hash.slice(-6)}</span>
}
