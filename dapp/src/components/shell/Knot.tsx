// The proquint mark is the endless knot: one closed line with no beginning and no end, crossing itself nine
// times, over and under by turns. Here it is as that one line (traced from public/pq.svg, on the same slanted
// grid), so it can do the two things the symbol is about:
//
//   <Knot />               a light travels the thread, round and round: something is under way
//   <Knot progress={0.4}/> the thread ties itself, from nothing to the whole knot: a wait that will end
//
// Decoration: hidden from assistive tech; say what is happening in text beside it.

/** The thread's corners on a 9 by 9 grid, in the order it runs. It starts as it comes out from under a crossing, and closes on itself. */
const LOOP: [number, number][] = [
  [4.5, 5], [4.5, 8.5], [6.5, 8.5], [6.5, 0.5], [8.5, 0.5], [8.5, 2.5], [0.5, 2.5], [0.5, 4.5],
  [8.5, 4.5], [8.5, 6.5], [0.5, 6.5], [0.5, 8.5], [2.5, 8.5], [2.5, 0.5], [4.5, 0.5],
]
/** Where a strand going up or down passes under the one going across, and the other way about. */
const UNDER_VERTICAL = new Set(['2.5,2.5', '4.5,4.5', '6.5,6.5', '2.5,6.5', '6.5,2.5'])
const UNDER_HORIZONTAL = new Set(['4.5,2.5', '2.5,4.5', '6.5,4.5', '4.5,6.5'])
const CROSSINGS = [2.5, 4.5, 6.5]
const KNOT_LENGTH = 64 // grid units, once round

type Piece = { d: string; start: number; length: number }

/** The thread cut where it passes under: nine pieces, in order, each knowing how far along the whole thread it starts. */
function pieces(): Piece[] {
  // walk the loop as a list of points, opening a gap of one cell wherever the strand is the lower one
  const runs: { points: [number, number][]; start: number; length: number }[] = []
  let run: { points: [number, number][]; start: number; length: number } | null = null
  let at = 0
  const open = (p: [number, number]) => { run = { points: [p], start: at, length: 0 }; runs.push(run) }
  const extend = (p: [number, number], by: number) => { run!.points.push(p); run!.length += by; at += by }

  LOOP.forEach((a, i) => {
    const b = LOOP[(i + 1) % LOOP.length]
    const vertical = a[0] === b[0]
    const from = vertical ? a[1] : a[0]
    const to = vertical ? b[1] : b[0]
    const dir = Math.sign(to - from)
    const point = (t: number): [number, number] => (vertical ? [a[0], t] : [t, a[1]])
    if (!run) open(a)
    let here = from
    const unders = CROSSINGS
      .filter((c) => (c - from) * dir > 0 && (to - c) * dir > 0)
      .filter((c) => (vertical ? UNDER_VERTICAL.has(`${a[0]},${c}`) : UNDER_HORIZONTAL.has(`${c},${a[1]}`)))
      .sort((x, y) => (x - y) * dir)
    for (const c of unders) {
      const stop = c - 0.5 * dir
      extend(point(stop), Math.abs(stop - here))
      at += 1 // the cell it passes under
      here = c + 0.5 * dir
      open(point(here))
    }
    extend(b, Math.abs(to - here))
  })
  // the walk ends by going under the crossing it started from, which opens one last, empty run: drop it
  if (runs[runs.length - 1].length === 0) runs.pop()
  return runs.map((r) => ({ d: `M${r.points.map((p) => p.join(' ')).join('L')}`, start: r.start, length: r.length }))
}

const PIECES = pieces()

// the mark's slanted grid, in pq.svg's own units: one cell across, one cell down, and where the grid begins
const GRID = 'matrix(28.6945 -9.7503 0 30.303 3.151 92.157)'

export function Knot({ progress, size = 72, className = '' }: { progress?: number; size?: number; className?: string }) {
  const parts = PIECES
  const tying = progress !== undefined
  const drawn = Math.max(0, Math.min(1, progress ?? 0)) * KNOT_LENGTH
  return (
    <svg className={`knot${tying ? ' tying' : ' running'} ${className}`} viewBox="0 0 264.583 369.291" height={size} aria-hidden="true">
      <g transform={GRID} fill="none" strokeWidth={0.66} strokeLinejoin="miter">
        {parts.map((p) => <path key={`b${p.start}`} className="knot-thread" d={p.d} />)}
        {parts.map((p) => {
          const shown = Math.max(0, Math.min(p.length, drawn - p.start))
          return (
            <path
              key={`l${p.start}`}
              className="knot-light"
              d={p.d}
              pathLength={p.length}
              style={tying
                ? { strokeDasharray: `${shown} ${KNOT_LENGTH}`, opacity: shown > 0 ? 1 : 0 }
                : ({ '--knot-at': p.start } as React.CSSProperties)}
            />
          )
        })}
      </g>
    </svg>
  )
}
