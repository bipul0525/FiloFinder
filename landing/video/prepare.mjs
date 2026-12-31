// node prepare.mjs <voice file>: finds when each word of voiceover.txt is said, cuts the voice in its silences and
// spreads it out, and writes build/voice.js. The film follows that file, so a new recording needs nothing else.
import fs from 'node:fs'; import { execFileSync } from 'node:child_process'
const here = import.meta.dirname, voice = process.argv[2] ?? here + '/voiceover.mp3', LEAD = .9
// How long to wait after some words, beside the pause that is in the recording.
const WAIT = [['Meet Feelo Finder.', .5], ['Command M.', .4], ['across.', .55], ['something?', .1], ['month.', .25], ['files.', .35], ['a path?', .1], ['there.', .45], ['right there.', .15], ['copy it.', .25], ['the words,', .1], ['the sound.', .25], ['Mark Up.', .45], ['an arrow.', .3], ['your steps.', .35], ['one click.', .7], ['your disk,', .3], ['clear it.', .45], ['you like.', .9], ['your Mac.', .15]]
fs.mkdirSync(here + '/build', { recursive: true }); if (!fs.existsSync(here + '/build/words')) execFileSync('swiftc', ['-parse-as-library', '-O', here + '/words.swift', '-o', here + '/build/words'], { stdio: 'ignore' })
const TEMPO = +(process.env.TEMPO ?? 1.05) // above 1, the voice goes faster; its pitch stays
execFileSync('ffmpeg', ['-v', 'error', '-y', '-i', voice, '-af', `atempo=${TEMPO}`, '-ar', '48000', '-ac', '1', here + '/build/voice.wav'])
const loud = (t) => { let s = 0; const a = Math.max(0, Math.round((t - .04) * 48000)), b = Math.min(pcm.length, a + 3840); for (let i = a; i < b; i++) s += pcm[i] ** 2; return s }
const raw = execFileSync('ffmpeg', ['-v', 'error', '-i', here + '/build/voice.wav', '-f', 'f32le', '-'], { maxBuffer: 1e9 }), pcm = new Float32Array(raw.buffer, raw.byteOffset, raw.length >> 2), long = pcm.length / 48000
const caught = execFileSync(here + '/build/words', [here + '/build/voice.wav'], { encoding: 'utf8' }).trim().split('\n').map((l) => { const [a, b, ...w] = l.trim().split(/\s+/); return { a: +a, b: +b, w: w.join(' ') } }).filter((x) => x.w)
// A name written as one word ("Philofinder.bpool.site.") is several words of the script; and a word starts where its sound does.
const SILENT = .6, parts = (w) => /^(ph|f)[a-z]*finder/i.test(w) ? /site/i.test(w) ? [['Feelo', .22], ['finder,', .26], ['dot,', .12], ['bee-pool,', .2], ['dot,', .08], ['site.', .12]] : [['Feelo', .42], ['Finder.', .58]] : [[w, 1]]
const heard = caught.flatMap(({ a, b, w }) => { while (a < b - .15 && loud(a + .04) < SILENT) a += .01; let t = a; return parts(w).map(([p, share]) => ({ w: p, a: t, b: t += (b - a) * share })) })
const said = fs.readFileSync(here + '/voiceover.txt', 'utf8').replace(/\[[^\]]*\]/g, '').split(/\s+/).filter(Boolean), plain = (w) => w.toLowerCase().replace(/[^a-z0-9]/g, '').replace(/^2$/, 'two').replace(/^3$/, 'three')
// The two rows of words side by side, with the fewest changes.
const cost = (x, y) => { const a = plain(x), b = plain(y); return a === b ? 0 : a[0] === b[0] || a.slice(-3) === b.slice(-3) ? .7 : 1.4 }, n = said.length, m = heard.length, d = Array.from({ length: n + 1 }, (_, i) => Array.from({ length: m + 1 }, (_, j) => i ? j ? 0 : i : j))
for (let i = 1; i <= n; i++) for (let j = 1; j <= m; j++) d[i][j] = Math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost(said[i - 1], heard[j - 1].w))
const when = Array(n); for (let i = n, j = m; i && j;) { if (Math.abs(d[i][j] - d[i - 1][j - 1] - cost(said[i - 1], heard[j - 1].w)) < 1e-9) { when[--i] = heard[--j] } else if (Math.abs(d[i][j] - d[i - 1][j] - 1) < 1e-9) i--; else j-- }
for (let i = 0; i < n; i++) if (!when[i]) { const p = when[i - 1] ?? { b: 0 }; let k = i; while (k < n && !when[k]) k++; const q = when[k] ?? { a: p.b + .3 * (k - i) }, w = (q.a - p.b) / (k - i); for (let z = i; z < k; z++) when[z] = { a: p.b + w * (z - i), b: p.b + w * (z - i + 1), w: '?' } }
// The quietest moment between two words is where the voice may be cut.
const quiet = (a, b) => { let best = a, low = Infinity; for (let t = a; t <= b; t += .01) { const l = loud(t); if (l < low * .98) { low = l; best = t } } return best }
const words = said.map((w) => w), index = (phrase, from = 0) => { const p = phrase.split(' '); for (let i = from; i <= n - p.length; i++) if (p.every((x, k) => words[i + k] === x)) return i; throw new Error('not in the script: ' + phrase) }
let last = 0, late = LEAD, from = 0; const pieces = []
for (const [phrase, wait] of WAIT) { const i = index(phrase, from) + phrase.split(' ').length - 1; from = i + 1; if (!when[i + 1]) continue; const cut = quiet(Math.max(when[i].b - .3, when[i].a + .12), when[i + 1].a + .22); if (loud(cut) > SILENT) { console.log('no pause after', phrase); continue } pieces.push([last, cut, late]); last = cut; late += wait }
pieces.push([last, long, late]); const at = (t) => t + (pieces.find(([a, b]) => t >= a && t < b) ?? pieces.at(-1))[2]
fs.writeFileSync(here + '/build/voice.js', `export const PIECES = ${JSON.stringify(pieces.map((p) => p.map((x) => +x.toFixed(3))))}\nexport const WORDS = ${JSON.stringify(said.map((w, i) => { const p = pieces.find(([x, y]) => (when[i].a + when[i].b) / 2 < y) ?? pieces.at(-1); return [w, +(Math.max(when[i].a, p[0]) + p[2]).toFixed(2), +(when[i].b + p[2]).toFixed(2)] }))}\nexport const LONG = ${(long + late).toFixed(2)}\n`)
console.log(said.map((w, i) => `${at(when[i].a).toFixed(1)} ${w}${plain(w) === plain(when[i].w) ? '' : ' (heard: ' + when[i].w + ')'}`).join('  '), '\nends', (long + late).toFixed(1))
