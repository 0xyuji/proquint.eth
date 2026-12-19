// Small parts every name view shares: the name in its slots, the life rail, and the icons.
import { useLayoutEffect, useRef } from 'react'
import { CONSTANTS } from '../../libs/contracts'
import { CONSONANTS, VOWELS, SHAPE, REEL, untilText, type Stage } from '../../libs/names'
import './name.css'

/**
 * The name in its ten slots: consonants in ink, vowels in the mark's gold, an empty slot its letter class.
 *
 * With `reels` it is a row of slot-machine reels (the front page headline): each slot is given the letters of
 * its strip from the top down, the new letter first and the one it replaces last, and the strip comes down
 * until the new letter sits in the window. A new `roll` number starts the reels again.
 */
export function NameMark({ name, letters, reels, roll = 0, size = 'xl' }: {
  name?: string
  letters?: string[]
  reels?: string[][]
  roll?: number
  size?: 'xl' | 'md' | 'sm'
}) {
  const chars = reels ? reels.map((rows) => rows[0]) : letters ?? (name ?? '').replace('-', '').toLowerCase().split('')
  const root = useRef<HTMLSpanElement>(null)
  useLetterWidths(root, !!reels)
  const cells = SHAPE.map((isVowel, i) => {
    if (reels) return <Reel key={i} rows={reels[i]} vowel={!!isVowel} index={i} roll={roll} />
    const ch = chars[i]
    const wrong = !!ch && !(isVowel ? VOWELS : CONSONANTS).includes(ch)
    const cls = ['pq-ch', isVowel ? 'v' : 'c', !ch && 'empty', wrong && 'wrong'].filter(Boolean).join(' ')
    return <span key={i} className={cls}>{ch ?? (isVowel ? 'v' : 'c')}</span>
  })
  const said = name ?? (chars.length === 10 ? `${chars.slice(0, 5).join('')}-${chars.slice(5).join('')}` : chars.join(''))
  const pace = reels ? { '--roll': `${REEL.roll}ms`, '--step': `${REEL.step}ms` } as React.CSSProperties : undefined
  return (
    <span className={`pq-name pq-${size}`} role="img" aria-label={said} ref={root} style={pace}>
      <span aria-hidden="true" className="pq-cells">{cells.slice(0, 5)}<span className="pq-dash">-</span>{cells.slice(5)}</span>
    </span>
  )
}

/**
 * One reel. The letter at rest is in the flow, unseen, to hold the slot's height and baseline; the strip lies
 * over it and is what is seen. The slot is as wide as the letter it is landing on, and gets there as it rolls;
 * at rest its width is simply set, so a late webfont re-measures the name without a slow stretch.
 */
function Reel({ rows, vowel, index, roll }: { rows: string[]; vowel: boolean; index: number; roll: number }) {
  const style = { '--w': `var(--w-${rows[0]})`, '--n': rows.length - 1, '--i': index } as React.CSSProperties
  return (
    <span className={`pq-ch reel ${vowel ? 'v' : 'c'}${rows.length > 1 ? ' rolling' : ''}`} style={style}>
      <span className="reel-rest">{rows[0]}</span>
      <span className="reel-strip" key={roll}>{rows.map((ch, r) => <span key={r}>{ch}</span>)}</span>
    </span>
  )
}

/**
 * Each letter's width in em, measured in the name's own type and written on it as --w-b, --w-a…, so a reel can
 * glide from one letter's width to the next. Measured again whenever a webfont comes in.
 */
function useLetterWidths(root: React.RefObject<HTMLSpanElement | null>, on: boolean) {
  useLayoutEffect(() => {
    const el = root.current
    if (!on || !el) return
    const all = CONSONANTS + VOWELS
    const measure = () => {
      const probe = document.createElement('span')
      probe.style.cssText = 'position:absolute;visibility:hidden;white-space:nowrap;pointer-events:none'
      for (const ch of all) { const s = document.createElement('span'); s.className = 'pq-ch'; s.textContent = ch; probe.appendChild(s) }
      el.appendChild(probe)
      const size = parseFloat(getComputedStyle(el).fontSize) || 1
      Array.from(probe.children).forEach((s, k) => el.style.setProperty(`--w-${all[k]}`, `${s.getBoundingClientRect().width / size}em`))
      probe.remove()
    }
    measure()
    const fonts = document.fonts
    let off = false
    fonts?.addEventListener?.('loadingdone', measure) // each face as it lands, not only once all are in
    void fonts?.ready?.then(() => { if (!off) measure() }) // and once more when all are: a face already in fires no event
    return () => { off = true; fonts?.removeEventListener?.('loadingdone', measure) }
  }, [root, on])
}

const svg = { viewBox: '0 0 24 24', width: 18, height: 18, fill: 'none', stroke: 'currentColor', strokeWidth: 1.6, strokeLinecap: 'round' as const, strokeLinejoin: 'round' as const, 'aria-hidden': true }

export const SpeakIcon = () => <svg {...svg}><path d="M5 10v4h3l4 3.5v-11L8 10H5z" /><path d="M15.5 9.2a4 4 0 0 1 0 5.6M18 6.8a7.5 7.5 0 0 1 0 10.4" /></svg>
export const DiceIcon = () => (
  <svg {...svg}>
    <rect x="4" y="4" width="16" height="16" rx="3.5" />
    <circle cx="9" cy="9" r="1.1" fill="currentColor" stroke="none" /><circle cx="15" cy="15" r="1.1" fill="currentColor" stroke="none" />
    <circle cx="15" cy="9" r="1.1" fill="currentColor" stroke="none" /><circle cx="9" cy="15" r="1.1" fill="currentColor" stroke="none" />
  </svg>
)
export const CopyIcon = () => <svg {...svg}><rect x="8" y="8" width="12" height="12" rx="2.5" /><path d="M16 8V6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h2" /></svg>
export const SearchIcon = () => <svg {...svg}><circle cx="11" cy="11" r="6.5" /><path d="m20 20-4.2-4.2" /></svg>
export const ArrowIcon = () => <svg {...svg} width={16} height={16}><path d="M5 12h14M13 6l6 6-6 6" /></svg>
export const CheckIcon = () => <svg {...svg}><path d="m5 12.5 4.5 4.5L19 7.5" /></svg>

const fmtDate = (s: number) => new Date(s * 1000).toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' })

/**
 * The life of a registered name as one line: Active, then 300 days of grace (renewable by anyone),
 * then a 65-day premium (open to anyone at a falling price), then free. "Now" is marked on it.
 */
export function LifecycleRail({ expiry, now, stage }: { expiry: number; now: number; stage: Stage }) {
  const graceEnd = expiry + CONSTANTS.GRACE_PERIOD
  const premiumEnd = expiry + CONSTANTS.GRACE_PLUS_PREMIUM
  const steps: { key: Stage; label: string; until: number | null; note: string }[] = [
    { key: 'active', label: 'Active', until: expiry, note: `until ${fmtDate(expiry)}` },
    { key: 'grace', label: 'Grace', until: graceEnd, note: '300 days · anyone can renew' },
    { key: 'premium', label: 'Premium', until: premiumEnd, note: '65 days · price falls to base' },
    { key: 'free', label: 'Free', until: null, note: `from ${fmtDate(premiumEnd)}` },
  ]
  const at = steps.findIndex(s => s.key === stage)
  return (
    <ol className="rail" aria-label="Where this name is in its life">
      {steps.map((s, i) => (
        <li key={s.key} className={i < at ? 'past' : i === at ? 'now' : 'next'}>
          <span className="rail-dot" aria-hidden="true" />
          <span className="rail-label">{s.label}{i === at && s.until ? <em> · {untilText(s.until, now)} left</em> : null}</span>
          <span className="rail-note">{s.note}</span>
        </li>
      ))}
    </ol>
  )
}
