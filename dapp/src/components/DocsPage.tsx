import { loadConfig } from '../libs/config'

const mono: React.CSSProperties = { fontFamily: "'SF Mono', 'Monaco', monospace" }

export function DocsPage() {
  return (
    <div className="container">
      <div className="card">
        <h1 style={{ marginBottom: '1.5rem' }}>Documentation</h1>

        <section style={{ marginBottom: '2rem' }}>
          <h2 style={{ fontSize: '1.25rem', marginBottom: '0.75rem', color: 'var(--accent)' }}>
            Overview
          </h2>
          <p style={{ lineHeight: 1.6, marginBottom: '0.75rem', fontSize: '0.95rem' }}>
            Human-readable, pronounceable 4-byte identifiers as ERC-721 NFTs with an on-chain registry.
            A proquint encodes <code style={mono}>bytes4</code> into an 11-character label like <code style={mono}>babab-dabab</code> using
            a consonant-vowel pattern (CVCVC-CVCVC). IDs are normalized so the smaller half always comes first.
          </p>
          <p style={{ lineHeight: 1.6, marginBottom: '0.75rem', fontSize: '0.95rem' }}>
            One contract: <strong>Proquint</strong> — registry, registrar, and ERC-721 merged into a single
            deployment (ownership, primary flag, expiry, resolvers, commit-reveal registration, renewals).
            A separate <strong>UniversalResolver</strong> serves metadata records.
          </p>
        </section>

        <section style={{ marginBottom: '2rem' }}>
          <h2 style={{ fontSize: '1.25rem', marginBottom: '0.75rem', color: 'var(--accent)' }}>
            Registration
          </h2>
          <ol style={{ lineHeight: 1.8, paddingLeft: '1.5rem', marginBottom: '1rem', fontSize: '0.95rem' }}>
            <li><strong>commit(hash)</strong> — payable (1 szabo fee). submit keccak256(ID, secret, recipient). Wait 25s–25min.</li>
            <li><strong>register(input)</strong> — reveal &amp; mint as caller's primary. Requires no existing primary.</li>
            <li><strong>registerReserve(input, to)</strong> — reveal &amp; mint directly to <code style={mono}>to</code> as a reserve (non-primary).</li>
            <li><strong>registerPremium(input, to)</strong> — premium-period re-registration as <code style={mono}>to</code>'s primary.</li>
            <li><strong>renew(input)</strong> — extend expiry. Anyone can renew any name.</li>
          </ol>
        </section>

        <section style={{ marginBottom: '2rem' }}>
          <h2 style={{ fontSize: '1.25rem', marginBottom: '0.75rem', color: 'var(--accent)' }}>
            Pricing
          </h2>
          <div style={{
            display: 'grid', gridTemplateColumns: 'auto 1fr', gap: '0.25rem 1rem',
            padding: '0.75rem 1rem', backgroundColor: 'var(--bg-secondary)', borderRadius: '6px',
            marginBottom: '0.75rem', fontSize: '0.9rem', ...mono,
          }}>
            <span style={{ color: 'var(--text-dim)' }}>Base</span><span>1 szabo / day (0.000365 ETH / year)</span>
            <span style={{ color: 'var(--text-dim)' }}>N years</span><span>(2ᴺ − 1) × 365 szabo</span>
            <span style={{ color: 'var(--text-dim)' }}>Twin</span><span>5× multiplier</span>
            <span style={{ color: 'var(--text-dim)' }}>Commit fee</span><span>0.000001 ETH (1 szabo)</span>
            <span style={{ color: 'var(--text-dim)' }}>Max</span><span>12 years</span>
          </div>
        </section>

        <section style={{ marginBottom: '2rem' }}>
          <h2 style={{ fontSize: '1.25rem', marginBottom: '0.75rem', color: 'var(--accent)' }}>
            Lifecycle
          </h2>
          <div style={{
            padding: '0.75rem 1rem', backgroundColor: 'var(--bg-secondary)', borderRadius: '6px',
            marginBottom: '0.75rem', fontSize: '0.85rem', ...mono, lineHeight: 1.7, overflowX: 'auto',
          }}>
            Registration → Expiry → Grace (300d) → Premium (65d) → Available
          </div>
          <ul style={{ lineHeight: 1.8, paddingLeft: '1.5rem', fontSize: '0.9rem' }}>
            <li><strong>Grace (300d):</strong> owner can renew, record still resolves.</li>
            <li><strong>Premium (65d):</strong> anyone re-registers with a decaying surcharge.</li>
            <li><strong>After 365d:</strong> fully available, no premium.</li>
          </ul>
        </section>

        <section style={{ marginBottom: '2rem' }}>
          <h2 style={{ fontSize: '1.25rem', marginBottom: '0.75rem', color: 'var(--accent)' }}>
            Primary &amp; Reserves
          </h2>
          <p style={{ lineHeight: 1.6, marginBottom: '0.75rem', fontSize: '0.9rem' }}>
            One <strong>primary</strong> per address — the reverse-registrar lookup. A primary is
            transfer-locked until cleared. Every other owned name is a <strong>reserve</strong>:
            owned outright, transferable, and promotable at any time.
          </p>
          <div style={{
            display: 'grid', gridTemplateColumns: 'auto auto 1fr', gap: '0.2rem 0.75rem',
            padding: '0.75rem 1rem', backgroundColor: 'var(--bg-secondary)', borderRadius: '6px',
            fontSize: '0.85rem', lineHeight: 1.7,
          }}>
            <strong style={{ color: 'var(--text-dim)' }}>Action</strong>
            <strong style={{ color: 'var(--text-dim)' }}>Who</strong>
            <strong style={{ color: 'var(--text-dim)' }}>Effect</strong>

            <span style={mono}>setPrimary(id)</span><span>Owner</span><span>Reserve → Primary (swaps existing)</span>
            <span style={mono}>clearPrimary()</span><span>Owner</span><span>Primary → Reserve (releases lock)</span>
            <span style={mono}>setAcceptsReserves(bool)</span><span>Anyone</span><span>Opt in/out of names minted to you by others (reserve + premium)</span>
            <span style={mono}>transferFrom</span><span>Owner</span><span>Reserve → Reserve at receiver (time fee)</span>
            <span style={mono}>rejectReserve(id)</span><span>Owner</span><span>Burn an active/free reserve — no refund</span>
            <span style={mono}>cleanReserve(id)</span><span>Anyone</span><span>Burn a fully-free reserve — releases the slot</span>
          </div>
        </section>

        <section style={{ marginBottom: '2rem' }}>
          <h2 style={{ fontSize: '1.25rem', marginBottom: '0.75rem', color: 'var(--accent)' }}>
            Anti-Sybil
          </h2>
          <ul style={{ lineHeight: 1.8, paddingLeft: '1.5rem', fontSize: '0.9rem' }}>
            <li><strong>Commit-reveal:</strong> 25s min delay, 25min max, plus a 1-szabo commit fee. Prevents front-running and free probing.</li>
            <li><strong>Transfer fee:</strong> every transfer deducts time from expiry — flat 7d under 12 owned IDs, then +1d per ID capped at 255d.</li>
            <li><strong>Primary lock:</strong> a primary cannot be moved until cleared.</li>
            <li><strong>Ownership cap:</strong> max 255 IDs per address. Minting a reserve to someone else needs their opt-in, and a fully-free reserve can be cleaned by anyone, so the cap can't be griefed.</li>
          </ul>
        </section>

        <section style={{ marginBottom: '2rem' }}>
          <h2 style={{ fontSize: '1.25rem', marginBottom: '0.75rem', color: 'var(--accent)' }}>
            Contracts
          </h2>
          <div style={{
            padding: '0.75rem 1rem', backgroundColor: 'var(--bg-secondary)', borderRadius: '6px',
            fontSize: '0.9rem', ...mono, lineHeight: 1.8,
          }}>
            <strong style={{ fontFamily: 'inherit' }}>Proquint</strong> — one contract: ERC-721 + registry + registrar (ownership, primary, expiry, resolvers, commit-reveal, renewals)<br />
            <strong style={{ fontFamily: 'inherit' }}>UniversalResolver</strong> — flat key/value records per node, ENS-compatible<br />
            Ethereum Mainnet (Chain 1): TBD
          </div>
        </section>

        <section>
          <h2 style={{ fontSize: '1.25rem', marginBottom: '0.75rem', color: 'var(--accent)' }}>
            Links
          </h2>
          <div style={{ display: 'flex', gap: '0.75rem', flexWrap: 'wrap' }}>
            <a
              href="https://github.com/namesys-eth/proquint.eth"
              target="_blank"
              rel="noopener noreferrer"
              style={{
                display: 'inline-block', padding: '0.65rem 1.25rem',
                backgroundColor: 'var(--primary)', color: 'var(--bg)',
                textDecoration: 'none', borderRadius: '6px', fontWeight: 500, fontSize: '0.9rem',
              }}
            >
              GitHub ↗
            </a>
            {loadConfig().explorerUrl && (
              <a
                href={loadConfig().explorerUrl}
                target="_blank"
                rel="noopener noreferrer"
                style={{
                  display: 'inline-block', padding: '0.65rem 1.25rem',
                  border: '1px solid var(--border)', color: 'var(--text)',
                  textDecoration: 'none', borderRadius: '6px', fontWeight: 500, fontSize: '0.9rem',
                }}
              >
                Explorer ↗
              </a>
            )}
          </div>
        </section>
      </div>
    </div>
  )
}
