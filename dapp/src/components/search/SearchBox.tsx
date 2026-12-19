import { useEffect, useId, useLayoutEffect, useMemo, useRef, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { getContractAddress } from '../../libs/config'
import { readQuery, type Query } from '../../libs/search'
import { bytes4ToProquint, proquintToBytes4, isTwin } from '../../libs/proquint'
import { CONSONANTS, VOWELS, SHAPE } from '../../libs/names'
import { useAvailability } from '../../hooks/useAvailability'
import { dustField, DUST_GONE } from '../../libs/dust'
import { wordStarting } from '../../libs/words'
import { NameMark, SearchIcon, ArrowIcon } from '../name/parts'
import './search.css'

const ZERO_ADDRESS = '0x0000000000000000000000000000000000000000'

/** What the front page's empty search bar says: the invitation first, then one of each thing it takes. */
const eg = (typed: string) => bytes4ToProquint(proquintToBytes4(typed)) // a name's halves in its own order
const PROMPTS = ['Start typing…', 'proquint.eth', eg('lunar-pilot'), proquintToBytes4('lunar-pilot'), eg('solar-tulip'), '0x70997970C51812dc3A010C7d01b50e0d17dc79C8']
/** On a phone the bar is narrower than a whole address, so the example is one in short. */
const PROMPTS_NARROW = [...PROMPTS.slice(0, -1), '0x7099…79C8']
const narrowBar = () => typeof window !== 'undefined' && !!window.matchMedia?.('(max-width: 640px)').matches

const stillMotion = () => typeof window !== 'undefined' && !!window.matchMedia?.('(prefers-reduced-motion: reduce)').matches

type Prompt = { text: string; at: number; phase: 'typing' | 'held' | 'dust' }

/**
 * Text that is typed out a letter at a time, held, then blown to dust all at once and replaced by the next,
 * round and round. `at` is which prompt is showing.
 */
function useTypedPrompt(prompts: readonly string[], on: boolean): Prompt & { still: boolean } {
  const [shown, setShown] = useState<Prompt>({ text: '', at: 0, phase: 'typing' })
  const [still] = useState(stillMotion)
  useEffect(() => {
    if (!on || still) return
    let i = 0
    let n = 0
    let phase: Prompt['phase'] = 'typing'
    let timer: ReturnType<typeof setTimeout>
    const step = () => {
      if (document.hidden) { timer = setTimeout(step, 1000); return } // nobody is looking
      const p = prompts[i]
      if (phase === 'typing' && n < p.length) {
        n += 1; setShown({ text: p.slice(0, n), at: i, phase })
        timer = setTimeout(step, p[n - 1] === ' ' ? 150 : 55 + Math.random() * 85) // a hand, not a metronome
      } else if (phase === 'typing') {
        phase = 'held'; setShown({ text: p, at: i, phase }); timer = setTimeout(step, i === 0 ? 2400 : 1700)
      } else if (phase === 'held') {
        phase = 'dust'; setShown({ text: p, at: i, phase }); timer = setTimeout(step, DUST_GONE)
      } else {
        i = (i + 1) % prompts.length; n = 0; phase = 'typing'
        setShown({ text: '', at: i, phase }); timer = setTimeout(step, 320)
      }
    }
    timer = setTimeout(step, 600)
    return () => { clearTimeout(timer); setShown({ text: '', at: 0, phase: 'typing' }) }
  }, [prompts, on, still])
  return on && !still ? { ...shown, still: false } : { text: prompts[0], at: 0, phase: 'held', still: true }
}

/** The typed prompt: plain letters behind a caret; when its time is up the whole line goes to dust (libs/dust.ts). */
function TypedPrompt({ text, at, phase }: Prompt) {
  const line = useRef<HTMLSpanElement>(null)
  const canvas = useRef<HTMLCanvasElement>(null)
  const field = useRef<ReturnType<typeof dustField> | null>(null)

  useEffect(() => () => { field.current?.destroy(); field.current = null }, [])

  useLayoutEffect(() => {
    if (phase !== 'dust' || !line.current || !canvas.current) return
    field.current ??= dustField(canvas.current)
    field.current.scatter(line.current.querySelectorAll<HTMLElement>('.ghost-ch'))
  }, [phase, at])

  return (
    <span className="sbox-ghost" aria-hidden="true">
      <canvas ref={canvas} className="sbox-dust" />
      <span ref={line} className={`sbox-ghost-line${phase === 'dust' ? ' gone' : ''}`}>
        {[...text].map((ch, i) => <span key={`${at}-${i}`} className="ghost-ch">{ch}</span>)}
      </span>
      {phase !== 'dust' && <span className={`sbox-caret${phase === 'held' ? ' blink' : ''}`} />}
    </span>
  )
}

type Row = { key: string; path: string; name?: string; text?: string; note?: string }

const pick = (set: string) => set[Math.floor(Math.random() * set.length)]
/** Half a name that starts with what was typed: a readable word when one fits (most of the time), else letters at random. */
function half(typed: string, at: 0 | 5, avoid?: string): string {
  const word = Math.random() < 0.75 ? wordStarting(typed, avoid) : undefined
  return word ?? SHAPE.slice(at, at + 5).map((v, i) => typed[i] ?? pick(v ? VOWELS : CONSONANTS)).join('')
}
/** A whole name that starts with what was typed. */
function complete(letters: string): string {
  const first = half(letters.slice(0, 5), 0)
  return `${first}-${half(letters.slice(5), 5, first)}`
}
/** The first letter that is in the wrong class for its slot, if any. */
function wrongAt(letters: string): number {
  for (let i = 0; i < letters.length; i++) if (!(SHAPE[i] ? VOWELS : CONSONANTS).includes(letters[i])) return i
  return -1
}

/** One result: a name, whether it can be had, and its price. */
function NameRow({ row, active }: { row: Row; active: boolean }) {
  const contractSet = getContractAddress() !== ZERO_ADDRESS
  const twin = row.name ? isTwin(proquintToBytes4(row.name)) : false
  // rows come and go with every keystroke: only one that has stayed a moment is looked up
  const [stayed, setStayed] = useState(false)
  useEffect(() => { const t = setTimeout(() => setStayed(true), 220); return () => clearTimeout(t) }, [])
  const { availability, failed } = useAvailability(contractSet && stayed && row.name && !twin ? row.name : '')
  const st = availability.status
  const [label, tone] = twin ? ['Reserved', 'mute']
    : !contractSet ? ['', 'mute']
    : failed ? ['No answer', 'mute']
    : st === 'loading' ? ['Checking', 'mute']
    : st === 'available' ? ['Available', 'ok']
    : st === 'premium' ? ['Premium', 'warn']
    : st === 'grace' ? ['Expired', 'warn']
    : st === 'burned' ? ['Burned', 'mute']
    : st === 'unavailable' ? ['Reserved', 'mute']
    : ['Registered', 'mute']
  return (
    <>
      <NameMark name={row.name} size="sm" />
      {row.note && <span className="sr-note">{row.note}</span>}
      {label && <span className={`pill ${tone}`}><span className="dot" aria-hidden="true" />{label}</span>}
      <span className={`sr-go${active ? ' on' : ''}`}><ArrowIcon /></span>
    </>
  )
}

/**
 * The search, as name services do it: type, and the results drop down as you go: the name itself with its status,
 * names that start the same way, an ID turned into its name, or an address. The arrow keys move through the
 * rows and Enter opens the one that is lit (the first, until they are used). A row always shows the name it
 * opens: a name's halves have one order, so a completion is shown in that order.
 */
export function SearchBox({ size = 'bar', onQuery, placeholder }: {
  size?: 'hero' | 'bar'
  onQuery?: (q: string) => void
  placeholder?: string
}) {
  const navigate = useNavigate()
  const [q, setQ] = useState('')
  const [open, setOpen] = useState(false)
  const [active, setActive] = useState(0)
  const box = useRef<HTMLDivElement>(null)
  const input = useRef<HTMLInputElement>(null)
  // the same query for as long as it reads the same: a dash, a space or a capital changes nothing below
  const queryKey = JSON.stringify(readQuery(q))
  const query = useMemo(() => JSON.parse(queryKey) as Query, [queryKey])
  const [narrow, setNarrow] = useState(narrowBar)
  useEffect(() => {
    const m = window.matchMedia?.('(max-width: 640px)')
    if (!m) return
    const on = () => setNarrow(m.matches)
    m.addEventListener('change', on)
    return () => m.removeEventListener('change', on)
  }, [])
  const typed = useTypedPrompt(narrow ? PROMPTS_NARROW : PROMPTS, size === 'hero' && !q)
  const listId = useId()

  useEffect(() => { onQuery?.(q) }, [q, onQuery])
  // "/" jumps to the search from anywhere that is not already a text field (the visible box takes it)
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== '/' || e.metaKey || e.ctrlKey || e.altKey) return
      const t = e.target as HTMLElement | null
      if (t && (t.tagName === 'INPUT' || t.tagName === 'TEXTAREA' || t.tagName === 'SELECT' || t.isContentEditable)) return
      if (!input.current || input.current.offsetParent === null) return
      if (document.querySelector('[aria-modal="true"]')) return // a dialog is open over the page
      e.preventDefault()
      input.current.focus()
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [])
  useEffect(() => {
    const close = (e: MouseEvent) => { if (box.current && !box.current.contains(e.target as Node)) setOpen(false) }
    document.addEventListener('mousedown', close)
    return () => document.removeEventListener('mousedown', close)
  }, [])

  const rows: Row[] = useMemo(() => {
    if (query.kind === 'address') return [{ key: 'addr', path: `/${encodeURIComponent(query.target)}`, text: query.target, note: 'Address' }]
    // an ID names the same name with its halves either way round: the row shows the name and that name's own ID
    if (query.kind === 'id') { const name = bytes4ToProquint(query.id); return [{ key: name, path: `/${name}`, name, note: proquintToBytes4(name) }] }
    if (query.kind !== 'name' || !query.letters) return []
    const letters = query.letters
    if (wrongAt(letters) >= 0) return []
    if (letters.length === 10) {
      const typed = `${letters.slice(0, 5)}-${letters.slice(5)}`
      const name = bytes4ToProquint(proquintToBytes4(typed))
      const first = letters.slice(0, 5)
      const similar = new Set<string>()
      while (similar.size < 3) { const n = bytes4ToProquint(proquintToBytes4(complete(first))); if (n !== name) similar.add(n) }
      return [
        { key: name, path: `/${name}`, name, note: name !== typed ? 'smaller half first' : undefined },
        ...[...similar].map((n) => ({ key: n, path: `/${n}`, name: n })),
      ]
    }
    // A name's halves have one order (the smaller first), and that is the name its page and its registration
    // carry: so a row shows that name, never one that opens as another. Completions that already read in the
    // typed order are preferred; the rest say that their halves were swapped.
    const seen = new Map<string, boolean>()
    for (let tries = 0; seen.size < 5; tries++) {
      const typedOrder = complete(letters)
      const name = bytes4ToProquint(proquintToBytes4(typedOrder))
      if (name === typedOrder || tries >= 40) seen.set(name, name !== typedOrder)
    }
    return [...seen].map(([name, swapped]) => ({ key: name, path: `/${name}`, name, note: swapped ? 'smaller half first' : undefined }))
  }, [query])

  const letters = query.kind === 'name' ? query.letters : ''
  const bad = letters ? wrongAt(letters) : -1
  // half-typed hex or a half-typed ENS name is not a mistake yet
  const raw = q.trim().toLowerCase()
  const partial = query.kind !== 'other' ? null
    : /^0x[0-9a-f]*$/.test(raw) ? 'An ID is 0x and 8 hex digits; an address is 0x and 40.'
    : /^[^\s/]+\.[a-z]{0,2}$/.test(raw) ? 'An ENS name ends in .eth.'
    : null
  const hint = partial ? partial
    : query.kind === 'other' ? 'Not a name, an ID (0x + 8 hex) or an address.'
    : bad >= 0 ? `Letter ${bad + 1} should be a ${SHAPE[bad] ? 'vowel: a i o u' : 'consonant: b d f g h j k l m n p r s t v z'}.`
    : letters && letters.length < 10 ? `Names with ${letters.length > 5 ? `${letters.slice(0, 5)}-${letters.slice(5)}` : letters}`
    : null

  const go = (path: string) => { setOpen(false); setQ(''); navigate(path) }
  const onKey = (e: React.KeyboardEvent) => {
    if (e.key === 'ArrowDown') { e.preventDefault(); if (!open) { setOpen(true); return } setActive((a) => Math.max(0, Math.min(a + 1, rows.length - 1))) }
    else if (e.key === 'ArrowUp') { e.preventDefault(); setActive((a) => Math.max(a - 1, 0)) }
    else if (e.key === 'Escape') setOpen(false)
  }

  const showList = open && (rows.length > 0 || !!hint)
  // something whole: Enter may go to it even with the list put away. Anything less only has suggestions,
  // and Enter never opens one that is not on screen.
  const whole = query.kind === 'address' || query.kind === 'id' || (query.kind === 'name' && letters.length === 10 && bad < 0)
  const submit = () => {
    if (!showList && !whole) { setOpen(true); return }
    const r = showList ? rows[active] ?? rows[0] : rows[0]
    if (r) go(r.path)
  }

  return (
    <div className={`sbox sbox-${size}${showList ? ' open' : ''}`} ref={box}
      onBlur={(e) => { if (!box.current?.contains(e.relatedTarget as Node | null)) setOpen(false) }}>
      <form role="search" onSubmit={(e) => { e.preventDefault(); submit() }}>
        <SearchIcon />
        <span className="sbox-in">
        <input
          ref={input}
          value={q}
          onChange={(e) => { setQ(e.target.value.slice(0, 80)); setOpen(true); setActive(0) }}
          onFocus={() => setOpen(true)}
          onKeyDown={onKey}
          placeholder={size === 'hero' ? undefined : placeholder ?? 'Search a name, ID or address'}
          aria-label="Search a name, ID or address"
          role="combobox" aria-autocomplete="list" aria-expanded={showList && rows.length > 0} aria-controls={listId} aria-describedby={hint ? `${listId}-hint` : undefined}
          aria-activedescendant={showList && rows[active] ? `${listId}-${active}` : undefined}
          autoComplete="off" autoCapitalize="off" autoCorrect="off" spellCheck={false}
        />
        {size === 'hero' && !q && (typed.still
          ? <span className="sbox-ghost" aria-hidden="true">{typed.text}</span>
          : <TypedPrompt text={typed.text} at={typed.at} phase={typed.phase} />)}
        </span>
        {q ? <button type="button" className="sbox-x" onClick={() => { setQ(''); setOpen(false); input.current?.focus() }} aria-label="Clear">×</button> : <kbd className="sbox-kbd" title="Press / to search">/</kbd>}
      </form>
      {showList && (
        <div className="sbox-list">
          {hint && <div id={`${listId}-hint`} role="status" className={`sbox-hint${bad >= 0 || (query.kind === 'other' && !partial) ? ' bad' : ''}`}>{hint}</div>}
          {rows.length > 0 && <div className="sbox-rows" role="listbox" id={listId} aria-label="Results">
          {/* rows are reached with the arrow keys from the field, which keeps the focus: so no tab stops, and a
              press must not take the focus away. Only a pointer that moves picks a row, not one resting where
              the list happens to open. */}
          {rows.map((r, i) => (
            <button key={r.key} id={`${listId}-${i}`} type="button" role="option" aria-selected={i === active} tabIndex={-1} className={`sr${i === active ? ' on' : ''}`}
              onMouseDown={(e) => e.preventDefault()} onMouseMove={() => { if (i !== active) setActive(i) }} onClick={() => go(r.path)}>
              {r.name ? <NameRow row={r} active={i === active} /> : (
                <>
                  <span className="sr-addr">{r.text}</span>
                  <span className="sr-note">{r.note}</span>
                  <span className={`sr-go${i === active ? ' on' : ''}`}><ArrowIcon /></span>
                </>
              )}
            </button>
          ))}
          </div>}
        </div>
      )}
    </div>
  )
}
