import { Link, NavLink, useLocation } from 'react-router-dom'
import { useAccount } from 'wagmi'
import { ConnectButton } from '../utils/ConnectButton'
import { getContractAddress, loadConfig } from '../../libs/config'
import { SearchBox } from '../search/SearchBox'
import { Knot } from './Knot'
import './shell.css'

const ZERO_ADDRESS = '0x0000000000000000000000000000000000000000'

const icon = { viewBox: '0 0 24 24', width: 18, height: 18, fill: 'none', stroke: 'currentColor', strokeWidth: 1.6, strokeLinecap: 'round' as const, strokeLinejoin: 'round' as const, 'aria-hidden': true }
const FindIcon = () => <svg {...icon}><circle cx="11" cy="11" r="6.5" /><path d="m20 20-4.2-4.2" /></svg>
const NamesIcon = () => <svg {...icon}><rect x="3.5" y="5" width="17" height="14" rx="3" /><path d="M7.5 10h9M7.5 14h5" /></svg>
const DocsIcon = () => <svg {...icon}><path d="M6 3.5h8l4 4v13H6z" /><path d="M14 3.5v4h4M9 12h6M9 15.5h6" /></svg>
const GearIcon = () => (
  <svg {...icon}>
    <circle cx="12" cy="12" r="3" />
    <path d="M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z" />
  </svg>
)

/** The brand slot: one place to change when this app becomes one namespace among several. */
function Brand() {
  return (
    <Link to="/" className="brand">
      <span className="brand-knot"><img src="/pq.svg" alt="" className="brand-mark" /><Knot className="brand-glint" /></span>
      <span className="brand-name">proquint</span>
    </Link>
  )
}

/** Which deployment the app points at, when it is not a live mainnet contract. Opens Settings. */
function DeploymentChip({ onClick }: { onClick: () => void }) {
  const cfg = loadConfig()
  const unset = getContractAddress() === ZERO_ADDRESS
  const label = unset ? 'No contract' : cfg.chainId === 31337 ? 'Anvil' : cfg.chainId === 1 ? null : `Chain ${cfg.chainId}`
  if (!label) return null
  return (
    <button type="button" className={`deploy-chip${unset ? ' unset' : ''}`} onClick={onClick} title="Network and contract settings">
      <span className="dot" aria-hidden="true" />
      <span className="deploy-l">{label}</span>
    </button>
  )
}

/**
 * The frame, as name services draw it: a bar along the top with the brand, the search (the front page has its own,
 * larger) and the account; on a phone, the pages as a tab bar along the bottom.
 */
export function TopBar({ onSettings }: { onSettings: () => void }) {
  const { isConnected } = useAccount()
  const { pathname } = useLocation()
  const onFront = pathname === '/'
  return (
    <>
      <header className="bar">
        <div className="bar-in">
          <div className="bar-l">
            <Brand />
            <DeploymentChip onClick={onSettings} />
          </div>
          <div className="bar-c">{!onFront && <SearchBox />}</div>
          <nav className="bar-r" aria-label="Main">
            {isConnected && <NavLink to="/profile" className="bar-link">My names</NavLink>}
            <NavLink to="/docs" className="bar-link">Docs</NavLink>
            <ConnectButton />
            <button type="button" className="icon-button" onClick={onSettings} title="Settings" aria-label="Settings"><GearIcon /></button>
          </nav>
        </div>
        {!onFront && <div className="bar-search-m"><SearchBox /></div>}
      </header>

      <nav className="tabbar" aria-label="Pages">
        <NavLink to="/" end><FindIcon /><span>Search</span></NavLink>
        <NavLink to="/profile"><NamesIcon /><span>My names</span></NavLink>
        <NavLink to="/docs"><DocsIcon /><span>Docs</span></NavLink>
        <button type="button" onClick={onSettings}><GearIcon /><span>Settings</span></button>
      </nav>
    </>
  )
}
