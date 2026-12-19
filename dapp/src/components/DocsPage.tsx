import { Link } from 'react-router-dom'
import { loadConfig } from '../libs/config'
import { NameMark } from './name/parts'
import './docs.css'

const SECTIONS = [
  ['names', 'Names'],
  ['registering', 'Registering'],
  ['pricing', 'Pricing'],
  ['lifecycle', 'Life of a name'],
  ['primary', 'Primary and reserves'],
  ['limits', 'Friction and limits'],
  ['contracts', 'Contracts'],
] as const

/** How proquint names work: the plain version first in each part, then the contract calls under it. */
export function DocsPage() {
  const explorer = loadConfig().explorerUrl
  return (
    <div className="container docs">
      <aside className="docs-toc">
        <p className="docs-k">How it works</p>
        <nav>
          {SECTIONS.map(([id, label]) => <a key={id} href={`#${id}`}>{label}</a>)}
        </nav>
        <div className="docs-links">
          <a href="https://github.com/namesys-eth/proquint.eth" target="_blank" rel="noopener noreferrer">Source ↗</a>
          {explorer && <a href={explorer} target="_blank" rel="noopener noreferrer">Explorer ↗</a>}
          <a href="https://arxiv.org/abs/0901.4016" target="_blank" rel="noopener noreferrer">The 2009 paper ↗</a>
        </div>
      </aside>

      <article className="docs-body">
        <header className="docs-head">
          <h1>How proquint names work</h1>
          <p>Readable, pronounceable 4-byte identifiers, each one an ERC-721 NFT with an on-chain registry. This is a research build with no production deployment.</p>
        </header>

        <section id="names" className="card docs-sec">
          <h2>Names</h2>
          <p>Proquint is short for <b>pro</b>nounceable <b>quint</b>uplet: five letters you can say. Every name is eleven characters: two halves of five letters, each half <b>consonant, vowel, consonant, vowel, consonant</b>. Each half stands for 16 bits, so a name is a spoken form of a 4-byte ID.</p>
          <div className="docs-shape">
            <NameMark name="babab-dabab" size="md" />
            <div className="docs-abc">
              <div><span>Consonants · 4 bits</span><code>b d f g h j k l m n p r s t v z</code></div>
              <div><span>Vowels · 2 bits</span><code className="v">a i o u</code></div>
            </div>
          </div>
          <p>The smaller half always comes first, so <code>zovam-fadoh</code> and <code>fadoh-zovam</code> are the same name, written the second way. Names whose two halves are equal (“twins”) are reserved and cannot be registered, which leaves 2,147,450,880 names.</p>
        </section>

        <section id="registering" className="card docs-sec">
          <h2>Registering</h2>
          <p>Registering takes two steps so that nobody can see the name you want and register it first. You <b>reserve</b> it with a commitment that hides the name (free apart from gas; your browser does a little proof of work), wait at least 25 seconds, then <b>claim</b> it within 25 minutes by revealing it and paying.</p>
          <table className="docs-t">
            <thead><tr><th>Call</th><th>What it does</th></tr></thead>
            <tbody>
              <tr><td><code>commit(hash)</code></td><td>Nonpayable. Commits to the normalized ID, secret, recipient, deployment and chain, with sender-bound proof of work at the configured difficulty.</td></tr>
              <tr><td><code>register(input)</code></td><td>Reveals and mints as the caller’s primary. The caller must have no primary.</td></tr>
              <tr><td><code>registerTo(input, to)</code></td><td>Reveals and mints to <code>to</code> as a reserve.</td></tr>
              <tr><td><code>registerPremium(input)</code></td><td>Claims a lapsed name in its premium window; the caller becomes holder and primary.</td></tr>
              <tr><td><code>renew(input)</code></td><td>Extends a name. Anyone can extend any name.</td></tr>
            </tbody>
          </table>
        </section>

        <section id="pricing" className="card docs-sec">
          <h2>Pricing</h2>
          <p>A year costs <b>0.000365 ETH</b>, one szabo a day. Paying for several years at once costs more each year: <b>N years cost (2ᴺ − 1) × 0.000365 ETH</b>. Extending once a year keeps it at the base price.</p>
          <dl className="bill docs-bill">
            <div><dt>1 year</dt><dd>0.000365 ETH</dd></div>
            <div><dt>2 years</dt><dd>0.001095 ETH</dd></div>
            <div><dt>3 years</dt><dd>0.002555 ETH</dd></div>
            <div><dt>Longest</dt><dd>12 years</dd></div>
            <div><dt>Reserving</dt><dd>No ETH fee, proof of work only</dd></div>
          </dl>
        </section>

        <section id="lifecycle" className="card docs-sec">
          <h2>Life of a name</h2>
          <ol className="docs-life">
            <li><b>Active</b><span>Until its expiry.</span></li>
            <li><b>Grace · 300 days</b><span>Expired, but anyone can pay to extend it. Lookups of its holder return nothing until it is extended.</span></li>
            <li><b>Premium · 65 days</b><span>Anyone can claim it, with a premium that falls every day.</span></li>
            <li><b>Free</b><span>A year after expiry, anyone can claim it at the base price.</span></li>
          </ol>
        </section>

        <section id="primary" className="card docs-sec">
          <h2>Primary and reserves</h2>
          <p>Each address has one <b>primary</b> name: the name it goes by. A primary cannot be transferred until it is cleared. Every other name an address holds is a <b>reserve</b>: held outright, transferable, and can be made primary at any time.</p>
          <table className="docs-t">
            <thead><tr><th>Call</th><th>Who</th><th>Effect</th></tr></thead>
            <tbody>
              <tr><td><code>setPrimary(id)</code></td><td>Holder</td><td>Reserve becomes primary, replacing the current one.</td></tr>
              <tr><td><code>clearPrimary()</code></td><td>Holder</td><td>Primary becomes a reserve, and can be sent again.</td></tr>
              <tr><td><code>transferFrom</code></td><td>Holder</td><td>Arrives as a reserve, minus the time fee.</td></tr>
              <tr><td><code>burn(id)</code></td><td>Holder</td><td>Gives up an active or free reserve for a refund from the contract’s balance, then the wait and the premium.</td></tr>
              <tr><td><code>setResolverForId(id, addr)</code></td><td>Holder</td><td>Points a live name at a custom resolver; zero follows the default.</td></tr>
            </tbody>
          </table>
        </section>

        <section id="limits" className="card docs-sec">
          <h2>Friction and limits</h2>
          <ul className="docs-ul">
            <li><b>Reserve, then claim.</b> At least 25 seconds, at most 25 minutes, with a configurable proof of work and no ETH fee. The owner can turn on a slow dynamic difficulty: an hour with 100 or more registrations adds a bit, quiet hours take one away, never below the base. Binding the recipient stops a reveal being redirected; it does not stop competing commitments.</li>
            <li><b>Time fee on transfer.</b> A transfer takes 7 days off the name while the receiver holds under 12 names, then a day per name held, at most 255.</li>
            <li><b>Primary lock.</b> A primary cannot be moved until it is cleared.</li>
            <li><b>255 names per address.</b> Anyone can pay to send someone unwanted reserves and fill their slots. The holder can burn them, but fully lapsed slots stay until they are burned or their IDs registered again.</li>
          </ul>
        </section>

        <section id="contracts" className="card docs-sec">
          <h2>Contracts</h2>
          <dl className="bill docs-bill">
            <div><dt>Proquint</dt><dd>ERC-721, registry and registrar in one contract: holders, primary, expiry, resolvers, reserve-and-claim, extending.</dd></div>
            <div><dt>UniversalResolver</dt><dd>Records kept per holder for each indexed node, in the namehash format only.</dd></div>
          </dl>
          <p className="docs-foot">Ready to find one? <Link to="/">Search names →</Link></p>
        </section>
      </article>
    </div>
  )
}
