// Plain helpers for name views: the letter classes, saying a name aloud, and time left.

export const CONSONANTS = 'bdfghjklmnprstvz'
export const VOWELS = 'aiou'
/** C V C V C - C V C V C, without the dash: 0 = consonant, 1 = vowel */
export const SHAPE = [0, 1, 0, 1, 0, 0, 1, 0, 1, 0]
/** How the headline's reels roll: how long one slot takes to land, and how much later each next slot starts (ms). */
export const REEL = { roll: 1600, step: 140 }

export const canSpeak = () => typeof window !== 'undefined' && 'speechSynthesis' in window

// The voice a name is said in. Only voices that come with the system, so nothing is downloaded: the first of
// VOICES that the system has (Kathy is a Mac voice, Zira a Windows one), and failing all of them whatever the
// system's default is.
// Speed and pitch are the same for all of them.
const VOICES = ['Kathy', 'Microsoft Zira', 'Samantha']
const RATE = 0.8
const PITCH = 0.9

function nameVoice(): SpeechSynthesisVoice | undefined {
  const all = window.speechSynthesis.getVoices().filter((v) => v.localService)
  for (const name of VOICES) {
    const v = all.find((x) => x.name === name || x.name.startsWith(`${name} `))
    if (v) return v
  }
  return undefined
}

// browsers load their voices late: ask once now, so they are there by the first press
if (canSpeak()) window.speechSynthesis.getVoices()

/** Say a name aloud, one half at a time. */
export function speak(name: string) {
  if (!canSpeak()) return
  window.speechSynthesis.cancel()
  const voice = nameVoice()
  for (const half of name.split('-')) {
    const u = new SpeechSynthesisUtterance(half)
    if (voice) { u.voice = voice; u.lang = voice.lang }
    u.rate = RATE
    u.pitch = PITCH
    window.speechSynthesis.speak(u)
  }
}

const DAY = 86400

/** How long until a moment, in the largest unit that still reads well. */
export function untilText(target: number, now: number): string {
  const d = target - now
  if (d <= 0) return 'now'
  const days = Math.floor(d / DAY)
  if (days >= 365) { const y = Math.floor(days / 365); const r = days % 365; return r ? `${y}y ${r}d` : `${y}y` }
  if (days >= 1) return `${days}d`
  const h = Math.floor(d / 3600)
  if (h >= 1) return `${h}h`
  return `${Math.max(1, Math.floor(d / 60))}m`
}

export type Stage = 'active' | 'grace' | 'premium' | 'free'
