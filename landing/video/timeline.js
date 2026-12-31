// When everything happens, in seconds of the film. All of it hangs on the words of the voice (build/voice.js, made by
// prepare.mjs), so a new recording moves the whole film along. The picture and the sound both read this file.
import { WORDS, LONG } from './build/voice.js'
/** When the words of `phrase` start; `k` picks a later word of it. */
const w = (phrase, k = 0) => { const p = phrase.split(' '); for (let i = 0; i <= WORDS.length - p.length; i++) if (p.every((x, j) => WORDS[i + j][0] === x)) return WORDS[i + k][1]; throw new Error('not said: ' + phrase) }
const site = w('Get it at', 3), pic = w('Click a picture,', 2)
export const T = {
  meet: Math.max(.15, w('Meet Feelo') - .75),
  two: w('Want two') - .3, m: w('Command M.', 1) + .05, grab: w('just drag', 1) - .1, drop: w('files across.', 1) + .3,
  ask: w('Looking for') - .3, f: w('Looking for') + .35, pdf: w('PDFs in') + .15, month: w('this month.', 1),
  words: w('Search the'), inside: w('words inside', 1), typed: w('your files.') + .1,
  got: w('Got a') + .05, paste: w('Paste it,') + .15, there: w('and it takes', 2) + .25,
  look: w('Click a') - .35, pic, tools: w('your tools'), rename: w('Rename it,') + .25, rotate: w('rotate it,') + .2, convert: w('convert it,') + .1, copy: w('copy it.') + .1,
  video: w('For a video,', 2) + .1, say: w('the words,', 1), hear: w('the sound.', 1),
  plan: w('Then try') + .05, mark: w('Mark Up.') + .25, arrow: w('Draw an'), arrowEnd: w('an arrow.', 1) + .45, steps: w('Number your') + .1, stepsEnd: w('your steps.', 1) + .5, hide: w('one click.', 1) + .1,
  disk: w('It even') - .4, storage: w('It even') + .2, clean: w('and helps') + .1, tick: w('clear it.') + .1,
  themes: w('Pick the') - .35, light: w('Pick the', 1) + .15, glass: w('you like.', 1) + .1,
  end: w('Feelo Finder. Free') - .5, mac: w('Free for'), site,
}
export const END = Math.max(LONG + 1.6, site + 4.1)
