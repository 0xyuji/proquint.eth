// Dictionary words that happen to be shaped like half a name: consonant, vowel, consonant, vowel, consonant,
// in the proquint alphabet (b d f g h j k l m n p r s t v z, and a i o u). Two of them make an example name a
// person can read at a glance, like lunar-pilot, where random letters make dabif-gohuk. They are only ever
// used for examples and suggestions: every name is still any ten letters of the right shape.
// This file imports nothing, so `npm test` checks every word against the shape.

export const WORDS = [
  'robot', 'salad', 'humid', 'vivid', 'tulip', 'sonar', 'radar', 'solar', 'polar', 'lunar', 'tidal',
  'nomad', 'rapid', 'valid', 'solid', 'timid', 'basil', 'satin', 'robin', 'bison', 'talon', 'salon', 'baton',
  'futon', 'motif', 'manor', 'major', 'tutor', 'sugar', 'vigor', 'rigor', 'humor', 'honor', 'donor',
  'motor', 'rotor', 'visor', 'razor', 'labor', 'savor', 'favor', 'vapor', 'pilot', 'pivot', 'divot', 'digit',
  'habit', 'limit', 'visit', 'posit', 'gamut', 'bonus', 'lotus', 'minus', 'torus', 'final', 'tonal', 'vital',
  'total', 'rival', 'naval', 'zonal', 'modal', 'nodal', 'mural', 'rural', 'moral', 'viral', 'sigil', 'vigil',
  'datum', 'forum', 'lapis', 'tapir', 'sitar', 'lidar', 'nadir', 'dinar', 'molar', 'titan', 'divan', 'mogul',
  'lupin', 'rosin', 'basin', 'radon', 'mason', 'piton', 'lipid', 'rigid', 'batik', 'sisal',
] as const

const any = <T,>(list: readonly T[], rand: () => number) => list[Math.floor(rand() * list.length)]

/** A word that starts with `prefix` (and is not `avoid`), or undefined when there is none. */
export function wordStarting(prefix: string, avoid?: string, rand: () => number = Math.random): string | undefined {
  const fit = WORDS.filter((w) => w.startsWith(prefix) && w !== avoid)
  return fit.length ? any(fit, rand) : undefined
}

/** Two different words with a dash between, as typed: the caller puts the halves in the name's own order. */
export function wordPair(rand: () => number = Math.random): string {
  const a = any(WORDS, rand)
  return `${a}-${wordStarting('', a, rand)}`
}
