import { Link } from 'react-router-dom'

/** One line: what this is and who made it, then the places outside it (the paper proquints come from, the source). */
export function Footer() {
  return (
    <footer className="foot">
      <div className="foot-in">
        <span className="foot-l"><b>Proquint Name System</b> v0.1.0 · by <a href="https://github.com/namesys-eth" target="_blank" rel="noopener noreferrer">NameSys.eth</a> · WTFPL.ETH</span>
        <nav className="foot-r" aria-label="More">
          <Link to="/docs">Docs</Link>
          <a href="https://arxiv.org/abs/0901.4016" target="_blank" rel="noopener noreferrer" title="Proquints: Identifiers that Are Readable, Spellable, and Pronounceable (2009), by Daniel S. Wilkerson">Wilkerson’s 2009 paper ↗</a>
          <a href="https://github.com/namesys-eth/proquint.eth" target="_blank" rel="noopener noreferrer">GitHub ↗</a>
        </nav>
      </div>
    </footer>
  )
}
