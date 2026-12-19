import { Link } from 'react-router-dom'
import { useState, useEffect, useCallback, useRef } from 'react'
import { getContractAddress } from '../../libs/config'
import { bytes4ToProquint, proquintToBytes4, calculatePrice, formatPrice } from '../../libs/proquint'
import { wordPair } from '../../libs/words'
import { readQuery } from '../../libs/search'
import { SHAPE, CONSONANTS, VOWELS, REEL } from '../../libs/names'
import { useAvailability } from '../../hooks/useAvailability'
import { NameMark, DiceIcon } from '../name/parts'
import { SearchBox } from '../search/SearchBox'
import './home.css'

const ZERO_ADDRESS = '0x0000000000000000000000000000000000000000'
/** An example name made of two readable words, its halves in the name's own order. */
const exampleName = () => bytes4ToProquint(proquintToBytes4(wordPair()))
const reducedMotion = () => typeof window !== 'undefined' && !!window.matchMedia?.('(prefers-reduced-motion: reduce)').matches
const randomChar = (isVowel: boolean) => { const set = isVowel ? VOWELS : CONSONANTS; return set[Math.floor(Math.random() * set.length)] }

const FILLERS = 2 // letters that pass through a slot between the old one and the new one

/**
 * Example names for the headline, as a slot machine: every `intervalMs` a new name, each slot's strip made of
 * the new letter, a couple that pass by, and the letter it replaces (see NameMark's reels). At rest, and for
 * anyone who asked for less motion, a strip is just its one letter.
 */
function useSlotMachine(intervalMs: number, paused: boolean) {
  const [reels, setReels] = useState<string[][]>(() => exampleName().replace('-', '').split('').map((ch) => [ch]))
  const [roll, setRoll] = useState(0)
  const shown = useRef<string[]>([])
  const landed = useRef<ReturnType<typeof setTimeout> | undefined>(undefined)
  useEffect(() => { shown.current = reels.map((rows) => rows[0]) }, [reels])

  const startSpin = useCallback(() => {
    clearTimeout(landed.current)
    const target = exampleName().replace('-', '').split('')
    const rest = target.map((ch) => [ch])
    if (reducedMotion()) { setReels(rest); return }
    setReels(target.map((ch, i) => {
      const old = shown.current[i] ?? ch
      const strip = [ch]
      for (let k = 0; k < FILLERS; k++) { // never the same letter twice running: that would read as a stall
        const above = strip[strip.length - 1]
        const below = k === FILLERS - 1 ? old : undefined
        let next = randomChar(SHAPE[i] === 1)
        while (next === above || next === below) next = randomChar(SHAPE[i] === 1)
        strip.push(next)
      }
      return [...strip, old]
    }))
    setRoll((n) => n + 1)
    // once the last slot has landed, the strips are put away: the name is ten letters again
    landed.current = setTimeout(() => setReels(rest), REEL.roll + 9 * REEL.step + 250)
  }, [])

  useEffect(() => {
    if (paused) return
    // the first roll comes sooner; after it, one every `intervalMs`, so every name rests as long as the others
    let next = setTimeout(function tick() {
      if (!document.hidden) startSpin()
      next = setTimeout(tick, intervalMs)
    }, 2500)
    return () => {
      clearTimeout(next); clearTimeout(landed.current)
      setReels((r) => r.map((rows) => [rows[0]])) // stopped mid-roll: straight to the name it was landing on
    }
  }, [startSpin, intervalMs, paused])

  return { reels, roll }
}

/** A suggested name as a chip, with a dot for whether it is free (said in words for those who do not see the dot). */
function IdeaChip({ name, contractSet }: { name: string; contractSet: boolean }) {
  const { availability } = useAvailability(contractSet ? name : '')
  const st = availability.status
  const tone = !contractSet || st === 'loading' ? '' : st === 'available' ? 'ok' : st === 'premium' ? 'warn' : 'taken'
  const said = tone === 'ok' ? 'available' : tone === 'warn' ? 'available at a premium' : tone === 'taken' ? 'not available' : ''
  return (
    <Link to={`/${name}`} className={`idea-chip ${tone}`} title={said ? `${name}: ${said}` : undefined}>
      <span className="dot" aria-hidden="true" />
      {name}
      {said && <span className="sr-only">, {said}</span>}
    </Link>
  )
}

const freshIdeas = () => { const set = new Set<string>(); while (set.size < 4) set.add(exampleName()); return [...set] }

export function HomePage() {
  const [q, setQ] = useState('')
  const [ideas, setIdeas] = useState(freshIdeas)
  const query = readQuery(q)
  const typing = query.kind === 'name' && query.letters.length > 0
  const { reels, roll } = useSlotMachine(6900, typing)
  const contractSet = getContractAddress() !== ZERO_ADDRESS
  const onQuery = useCallback((v: string) => setQ(v), [])

  return (
    <div className="container home">
      <section className="home-hero">
        <h1 className="home-name">
          {typing && query.kind === 'name'
            ? <NameMark letters={query.letters.split('')} size="xl" />
            : <NameMark reels={reels} roll={roll} size="xl" />}
        </h1>
        <p className="home-sub">A name you can say out loud, for your address on Ethereum.</p>

        <SearchBox size="hero" onQuery={onQuery} />

        <div className="ideas">
          <span className="ideas-k">Try</span>
          {ideas.map((n) => <IdeaChip key={n} name={n} contractSet={contractSet} />)}
          <button type="button" className="icon-btn" onClick={() => setIdeas(freshIdeas())} title="Other names" aria-label="Show other names"><DiceIcon /></button>
        </div>
      </section>

      <p className="home-more">From {formatPrice(calculatePrice(1))} ETH per year · <Link to="/docs">How names work →</Link></p>
    </div>
  )
}
