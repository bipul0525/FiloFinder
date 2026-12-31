// node sound.mjs <picture.mp4> <out.mp4>: lays the voice, the music and the small sounds under the picture.
// The music is made here, note by note; nothing in it comes from anywhere else.
import fs from 'node:fs'; import os from 'node:os'; import { execFileSync, spawnSync } from 'node:child_process'
import { T, END } from './timeline.js'; import { PIECES as VOICE } from './build/voice.js'
const SR = 48000, N = Math.ceil(END * SR), here = import.meta.dirname, [picture, target] = process.argv.slice(2), TAU = Math.PI * 2
const track = () => [new Float32Array(N), new Float32Array(N)], music = track(), fx = track(), voice = track()
let seed = 5; const noise = () => ((seed = (seed * 16807) % 2147483647) / 1073741824) - 1
/** Adds `len` seconds of f(seconds since `t`) at `t`, `pan` from -1 (left) to 1. */
function add(to, t, len, gain, f, pan = 0) { const a = Math.round(t * SR), l = gain * Math.sqrt((1 - pan) / 2) * 1.414, r = gain * Math.sqrt((1 + pan) / 2) * 1.414; for (let i = Math.max(0, -a); i < len * SR && a + i < N; i++) { const v = f(i / SR); to[0][a + i] += v * l; to[1][a + i] += v * r } }
const hz = (m) => 440 * 2 ** ((m - 69) / 12), soft = (x, len, a = .004, r = .03) => Math.min(1, x / a) * Math.min(1, Math.max(0, (len - x) / r))
/** Filtered noise; f(x) is the middle of the band at x seconds. */
const hiss = (f, q = 1) => { let lo = 0, band = 0; return (x) => { const k = 2 * Math.sin(Math.PI * Math.min(f(x), 9000) / SR); lo += k * band; const hi = noise() - lo - band / q; band += k * hi; return band } }

// ---- the music: 100 beats a minute, starting as FiloFinder comes in
const BEAT = .6, BAR = 2.4, HIT = T.meet + .15, DULL = 0, FIRST = HIT, BARS = DULL + Math.floor((END - 2.3 - HIT) / BAR)
const piano = (t, m, len, g, pan) => { const f = hz(m); add(music, t, len, g, (x) => soft(x, len, .006, .25) * Math.exp(-x * 1.5) * (Math.sin(TAU * f * x + 1.1 * Math.exp(-x * 5) * Math.sin(TAU * f * 2 * x)) + .22 * Math.sin(TAU * f * 2.002 * x) * Math.exp(-x * 3)), pan) }
const wood = (t, m, g, pan) => { const f = hz(m); add(music, t, .7, g, (x) => soft(x, .7, .002) * (Math.sin(TAU * f * x) * Math.exp(-x * 8) + .3 * Math.sin(TAU * f * 3.93 * x) * Math.exp(-x * 26)), pan) }
const bass = (t, m, len, g) => { const f = hz(m); add(music, t, len, g, (x) => soft(x, len, .01, .08) * Math.exp(-x * 1.2) * Math.tanh(1.5 * Math.sin(TAU * f * x) + .3 * Math.sin(TAU * f * 2 * x))) }
const kick = (t, g) => add(music, t, .3, g, (x) => soft(x, .3, .001) * Math.exp(-x * 14) * Math.sin(TAU * (48 * x + 5 * (1 - Math.exp(-x * 34)))))
const snap = (t, g) => { const h = hiss(() => 1900, 1.4); add(music, t, .16, g, (x) => h(x) * (Math.exp(-x * 42) + .5 * Math.exp(-Math.abs(x - .012) * 300)), .15) }
const shake = (t, g) => { const h = hiss(() => 7200, 1.2); add(music, t, .07, g, (x) => h(x) * soft(x, .07, .012) * Math.exp(-x * 45), -.3) }
const FILO = [[41, [60, 65, 67, 69]], [40, [60, 64, 67, 72]], [38, [60, 62, 65, 69]], [34, [58, 62, 65, 69]]]
const TUNE = [[81, 0, 79, 77, 0, 72, 74, 0], [79, 0, 76, 0, 72, 0, 74, 76], [77, 0, 74, 72, 0, 69, 72, 0], [74, 0, 72, 0, 74, 77, 0, 79]]
for (let b = 0; b < BARS; b++) {
  const t = FIRST + b * BAR, [root, chord] = FILO[b % 4]
    for (const [e, len, g] of [[0, 1, .05], [1.5, .8, .036], [3, .9, .04]]) chord.forEach((m, i) => piano(t + e * BEAT + i * .008, m, len, g, (i - 1.5) * .35))
    bass(t, root, .8, .14); bass(t + 1.5 * BEAT, root, .45, .1); bass(t + 2.5 * BEAT, root + 7, .5, .1); kick(t, .34); kick(t + 2 * BEAT, .3); snap(t + BEAT, .1); snap(t + 3 * BEAT, .1)
    for (let i = 0; i < 8; i++) { shake(t + i * BEAT / 2 + (i % 2 ? .025 : 0), i % 2 ? .1 : .06); const m = TUNE[(b - DULL) % 4][i]; if (m && ((b - DULL) % 8 < 6 || i < 4)) wood(t + i * BEAT / 2 + (i % 2 ? .02 : 0), m, .06, i % 2 ? .35 : -.35) }
}
const last = FIRST + BARS * BAR; [53, 60, 65, 69, 72, 77].forEach((m, i) => piano(last - 2.4 + i * .05, m, 2.3, .045, (i - 2.5) * .2)); bass(last - 2.4, 41, 2, .12); [65, 69, 72, 77, 84].forEach((m, i) => { piano(last + i * .06, m, 1.9, .05, (i - 2) * .25); wood(last + i * .06, m + 12, .04, (i - 2) * .3) }); bass(last, 29 + 12, 1.8, .13); kick(last, .26)
// A small room round it.
for (const ch of [0, 1]) { const dry = music[ch], wet = new Float32Array(N); for (const d of [1557, 1617, 1491, 1422].map((x) => Math.round(x * 1.35) + ch * 31)) { const y = new Float32Array(N); let low = 0; for (let i = 0; i < N; i++) { const back = i >= d ? y[i - d] : 0; low = back * .65 + low * .35; y[i] = dry[i] + low * .74; wet[i] += back * .25 } } for (let i = 0; i < N; i++) dry[i] += wet[i] * .2 }
const fade = Math.round(1.1 * SR); for (const ch of music) for (let i = 0; i < fade; i++) ch[N - 1 - i] *= i / fade

// ---- the small sounds
const popS = (t, m = 72, g = .16, pan = 0) => add(fx, t, .14, g, (x) => soft(x, .14, .002) * Math.exp(-x * 34) * Math.sin(TAU * hz(m) * x * (1 + .5 * Math.exp(-x * 60))), pan)
const click = (t, g = .22, pan = 0) => { const h = hiss(() => 3200, 1.6); add(fx, t, .05, g, (x) => h(x) * Math.exp(-x * 190) + .4 * Math.sin(TAU * 1500 * x) * Math.exp(-x * 260), pan); const k = hiss(() => 2400, 1.6); add(fx, t + .075, .04, g * .55, (x) => k(x) * Math.exp(-x * 230), pan) }
const tap = (t, g = .3, pan = 0) => { const h = hiss(() => 1500 + 500 * noise(), 1.2); add(fx, t, .09, g, (x) => h(x) * Math.exp(-x * 75) + .5 * Math.sin(TAU * 170 * x) * Math.exp(-x * 60), pan) }
const whoosh = (t, len = .6, g = .17, a = 350, b = 2200) => { const l = hiss((x) => a + (b - a) * Math.sin(x / len * Math.PI), .9); add(fx, t, len, g, (x) => l(x) * Math.sin(x / len * Math.PI) ** 2) }
const bell = (t, ms, g = .09, gap = .07) => ms.forEach((m, i) => add(fx, t + i * gap, 1.1, g, (x) => soft(x, 1.1, .003) * Math.exp(-x * 4.2) * (Math.sin(TAU * hz(m) * x) + .3 * Math.sin(TAU * hz(m) * 2.76 * x) * Math.exp(-x * 9)), i % 2 ? .3 : -.3))
const thud = (t, g = .3) => add(fx, t, .2, g, (x) => soft(x, .2, .002) * Math.exp(-x * 24) * Math.sin(TAU * (70 * x + 2.5 * (1 - Math.exp(-x * 40)))))
const no = (t) => [0, .13].forEach((d) => add(fx, t + d, .12, .085, (x) => soft(x, .12, .004) * Math.exp(-x * 14) * Math.tanh(2 * Math.sin(TAU * 185 * (d ? .84 : 1) * x))))
whoosh(T.meet, .7, .26); whoosh(T.end, .8, .2); popS(T.meet + .45, 72, .12)
for (const t of [T.words, T.got, T.pic, T.rename, T.rotate, T.convert, T.copy, T.video, T.say, T.hear, T.plan, T.mark, T.steps, T.hide, T.storage, T.tick, T.light]) click(t, .3)
for (const t of [T.m, T.f, T.paste, T.there]) tap(t, .36)
for (const [t, n] of [[T.pdf, 7], [T.month - .35, 5], [T.inside - .1, 3], [T.typed - .15, 3]]) for (let i = 0; i < n; i++) tap(t + i * .055, .15, (i - 2) * .12)
for (const t of [T.two, T.ask, T.look, T.plan, T.disk, T.themes]) popS(t + .12, 72, .09, -.4)
whoosh(T.m, .4, .1, 500, 1800); popS(T.grab, 67, .12); whoosh(T.grab + .1, Math.max(.3, T.drop - T.grab - .1), .07, 400, 1200); popS(T.drop, 60, .16); bell(T.drop + .2, [77, 81, 84], .07)
bell(T.month + .1, [84, 88], .05); bell(T.typed + .1, [81, 86], .045); bell(T.there + .1, [84, 89], .06); bell(T.rotate + .15, [77, 81], .04); popS(T.pic + .1, 75, .1, .3); popS(T.video + .1, 75, .1, .3)
whoosh(T.mark, .4, .1, 500, 1800); whoosh(T.arrow + .1, Math.max(.3, T.arrowEnd - T.arrow), .06, 900, 2600); [0, .5, 1].forEach((k, i) => popS(T.steps + .3 + (T.stepsEnd - T.steps - .3) * k, 70 + i * 4, .16)); bell(T.hide + .15, [76, 81, 88], .07)
popS(T.storage + .1, 72, .1); popS(T.clean + .1, 74, .1); popS(T.tick + .05, 79, .1); bell(T.light, [72, 79], .045); bell(T.glass, [69, 76], .045)
popS(T.end + .3, 65, .16); popS(T.site, 77, .16); bell(T.site + .05, [77, 84], .05)

// ---- the voice, cut in its silences
const CLEAN = 'highpass=f=70,acompressor=threshold=-22dB:ratio=2.2:attack=8:release=140:makeup=2'
// Every recording is brought to the same loudness first.
const level = +spawnSync('ffmpeg', ['-hide_banner', '-i', here + '/build/voice.wav', '-af', CLEAN + ',ebur128', '-f', 'null', '-'], { encoding: 'utf8' }).stderr.match(/I:\s+(-[\d.]+) LUFS\s+Threshold/)[1], gain = -18.7 - level; console.log('voice', level, 'LUFS, gain', gain.toFixed(1), 'dB')
const raw = execFileSync('ffmpeg', ['-v', 'error', '-i', here + '/build/voice.wav', '-af', `${CLEAN},volume=${gain}dB,alimiter=limit=0.8:level=0:attack=3:release=50`, '-ar', SR, '-ac', '1', '-f', 'f32le', '-'], { maxBuffer: 1e8 }), said = new Float32Array(raw.buffer, raw.byteOffset, raw.length >> 2)
for (const [a, b, d] of VOICE) for (let i = Math.round(a * SR), e = Math.min(said.length, Math.round(b * SR)), s = i; i < e; i++) { const g = Math.min(1, (i - s) / 480, (e - i) / 480), o = i + Math.round(d * SR); if (o < N) { voice[0][o] += said[i] * g; voice[1][o] += said[i] * g } }

const tmp = fs.mkdtempSync(os.tmpdir() + '/film-sound-'), save = (name, [l, r]) => { const d = new Float32Array(N * 2); for (let i = 0; i < N; i++) { d[i * 2] = l[i]; d[i * 2 + 1] = r[i] } fs.writeFileSync(`${tmp}/${name}`, Buffer.from(d.buffer)); return ['-f', 'f32le', '-ar', SR, '-ac', '2', '-i', `${tmp}/${name}`] }
const MUSIC = process.env.MUSIC ?? .46, FX = process.env.FX ?? .36 // how loud beside the voice
// The music steps back while the voice speaks.
const graph = `[0]volume=0dB,asplit=3[v][key][vs];[1]volume=${MUSIC}[m];[m][key]sidechaincompress=threshold=0.02:ratio=2.5:attack=60:release=450[md];[2]volume=${FX}[f];[md]asplit=2[md1][mds];[v][md1][f]amix=inputs=3:normalize=0,alimiter=limit=0.84:level=0:attack=4:release=60[out]`
execFileSync('ffmpeg', ['-v', 'error', '-y', ...save('v', voice), ...save('m', music), ...save('f', fx), '-filter_complex', graph, '-map', '[out]', '-c:a', 'pcm_s16le', `${tmp}/all.wav`, '-map', '[vs]', '-c:a', 'pcm_s16le', process.env.STEMS ? process.env.STEMS + '/voice.wav' : `${tmp}/vs.wav`, '-map', '[mds]', '-c:a', 'pcm_s16le', process.env.STEMS ? process.env.STEMS + '/music.wav' : `${tmp}/ms.wav`], { stdio: 'inherit' })
if (picture === '-') fs.copyFileSync(`${tmp}/all.wav`, target)
else execFileSync('ffmpeg', ['-v', 'error', '-y', '-i', picture, '-i', `${tmp}/all.wav`, '-c:v', 'libx264', '-preset', 'slow', '-crf', process.env.CRF ?? '21', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-b:a', '160k', '-movflags', '+faststart', '-t', String(END), target], { stdio: 'inherit' })
fs.rmSync(tmp, { recursive: true })
