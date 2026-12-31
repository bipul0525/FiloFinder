// The landing page film on a 1920 × 1080 canvas: drawFilm(c, t) draws the picture for any moment t, always the same one.
// Everything inside FiloFinder's window is the real app, photographed step by step by a test build (DebugFilm.swift).
import { T, END } from './timeline.js'
const W = 1920, H = 1080, WW = 1200, WH = 700, FIT = 1.42, PINK = '#fa3459', INK = '#141013', PAPER = '#fffbfa'
const pics = {}, clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x)), mix = (a, b, p) => a + (b - a) * p, run = (t, from, len) => clamp((t - from) / len)
const out = (p) => 1 - (1 - p) ** 4, both = (p) => p < .5 ? 4 * p ** 3 : 1 - (-2 * p + 2) ** 3 / 2, pop = (p) => p <= 0 ? 0 : 1 + 2.1 * (p - 1) ** 3 + 1.1 * (p - 1) ** 2
const box = (c, x, y, w, h, r) => { c.beginPath(); c.roundRect(x, y, w, h, r) }
const faded = (c, a, fn) => { if (a <= .002) return; c.save(); c.globalAlpha *= clamp(a); fn(); c.restore() }
const about = (c, x, y, s, fn) => { if (s <= 0) return; c.save(); c.translate(x, y); c.scale(s, s); c.translate(-x, -y); fn(); c.restore() }
function text(c, s, x, y, size, { weight = 600, color = INK, align = 'left', face = 'Rubik' } = {}) { c.font = `${weight} ${size}px ${face}`; c.letterSpacing = weight === 800 ? `${-size * .03}px` : '0px'; c.fillStyle = color; c.textAlign = align; c.textBaseline = 'alphabetic'; c.fillText(s, x, y); c.letterSpacing = '0px' }

// ---- the desk behind the window: a soft, slow gradient in a few moods
const MOODS = { grey: ['#a7a2a6', '#6d676d', '#c9c4c6'], pink: ['#ff8c9f', '#b32a50', '#ffc3b0'], light: ['#d9cfcc', '#a3979a', '#f4ece8'], glass: ['#5a2540', '#150c13', '#a03a5c'] }
function desk(c, mood, t) {
  const [a, b, glow] = MOODS[mood], g = c.createLinearGradient(0, 0, W, H); g.addColorStop(0, a); g.addColorStop(1, b); c.fillStyle = g; c.fillRect(0, 0, W, H)
  for (const [x, y, r, s] of [[420, 180, 900, .13], [1500, 950, 1000, .1]]) { const xx = x + Math.sin(t * s + r) * 160, yy = y + Math.cos(t * s * 1.3) * 110, d = c.createRadialGradient(xx, yy, 0, xx, yy, r); d.addColorStop(0, glow + 'aa'); d.addColorStop(1, glow + '00'); c.fillStyle = d; c.fillRect(0, 0, W, H) }
}
const DESK = [[0, 'pink'], [T.light, 'light'], [T.glass, 'glass'], [T.end, 'pink']]

// ---- a track of values that glide from one to the next: [when, how long it takes, …values]
function glide(track, t) { let v = track[0].slice(2); for (let i = 1; i < track.length; i++) { const [at, len, ...to] = track[i]; if (t <= at) break; const p = both(run(t, at, len)); v = v.map((x, k) => mix(x, to[k], p)) } return v }

// Mark Up is a window of its own, over the other one: where it stands, and a point of it on the big window.
const MX = 90, MY = 16, MS = .95, MW = 1040, MH = 700, mk = (x, y) => [MX + x * MS, MY + y * MS], draw = (x, y) => mk(120 + x * 2 / 3, 97 + y * 2 / 3)
const DOTS = [[210, 480], [400, 310], [600, 310]], dot = (i) => mix(T.steps + .3, T.stepsEnd, i / 2)

// The camera, in the window's own points: [when, how long, middle x, middle y, how near].
const CAMERA = [[0, 0, 600, 350, .96], [T.meet + .1, 2.6, 600, 350, 1.04],
  [T.two, .8, 600, 350, 1], [T.grab - .5, .9, 640, 230, 1.32], [T.ask - .1, .7, 600, 330, 1.05],
  [T.f, .9, 600, 255, 1.42], [T.there + .1, .9, 520, 330, 1.14],
  [T.look, .7, 640, 345, 1.06], [T.pic + .2, 1, 860, 340, 1.38], [T.tools, .9, 900, 400, 1.55], [T.video - .4, .8, 880, 360, 1.42],
  [T.plan - .3, .7, 820, 380, 1.3], [T.mark + .1, .7, 600, 350, 1.02], [T.arrow - .1, .9, 600, 325, 1.15], [T.hide - 1.1, .9, 520, 420, 1.28],
  [T.disk, .6, 600, 350, 1], [T.storage + .4, 1, 640, 330, 1.35], [T.clean - .1, .8, 620, 300, 1.42], [T.themes, .7, 600, 350, 1], [T.light, 4, 600, 350, 1.035]]

// What the app shows: [when, picture]. `fade` is only for a jump the viewer did not see a click for.
const APP = [[0, 'main'], [T.m + .1, 'sp0'], [T.grab - .1, 'sp1'], [T.drop + .05, 'sp2'],
  [T.ask, 'docs1', .3], [T.f + .1, 'f0'], [T.pdf + .35, 'q1'], [T.month, 'q2'], [T.words + .05, 'x0'], [T.inside, 'x01'], [T.typed, 'x1'], [T.got, 'f0'], [T.paste + .05, 'p1'], [T.there, 'p2'],
  [T.look, 'w0', .3], [T.pic, 'i0'], [T.rename + .1, 'i1'], [T.rotate + .1, 'i2'], [T.video, 'v2'], [T.plan, 't0'],
  [T.disk, 'filo', .3], [T.storage, 'storage'], [T.clean, 'k1', .25], [T.tick, 'k2'], [T.themes, 'filo', .3], [T.light, 'light', .45], [T.glass, 'glass', .45], [T.end, 'filo', .5]]
const MARK = [[T.mark, 'm0'], ...Array.from({ length: 10 }, (_, i) => [mix(T.arrow + .15, T.arrowEnd, i / 9), 'a' + (i + 1)]), [T.steps, 'n0'], ...DOTS.map((_, i) => [dot(i), 'n' + (i + 1)]), [T.hide + .12, 'h1']]

// The pointer: [arrives, x, y], and when it clicks.
const HAND = [[0, 760, 470], [T.m + .3, 700, 420], [T.grab - .1, 536, 140], [T.drop, 668, 160], [T.drop + .9, 760, 300], [T.f + .3, 900, 420],
  [T.words, 393, 130], [T.words + .8, 700, 420], [T.got - .05, 283, 130], [T.got + .75, 700, 420],
  [T.pic - .05, 392, 322], [T.tools + .2, 960, 580], [T.rename, 889, 538], [T.rotate, 1036, 499], [T.convert, 1164, 499], [T.copy, 1020, 538],
  [T.video, 736, 322], [T.say, 950, 499], [T.hear, 1146, 499], [T.plan, 506, 464], [T.mark, 912, 499], [T.arrow, ...draw(430, 640)], [T.arrowEnd, ...draw(245, 518)], [T.steps, ...mk(489, 52)],
  ...DOTS.map(([x, y], i) => [dot(i), ...draw(x, y)]), [T.hide, ...mk(141, 672)], [T.disk - .05, ...mk(141, 672)], [T.storage, 72, 595], [T.storage + .8, 790, 490], [T.tick, 291, 305], [T.themes + .1, 1000, 160], [T.light - .05, 1119, 24], [T.glass + .9, 1000, 560]]
const CLICKS = [T.words, T.got, T.pic, T.rename, T.rotate, T.convert, T.copy, T.video, T.say, T.hear, T.plan, T.mark, T.steps, ...DOTS.map((_, i) => dot(i)), T.hide, T.storage, T.tick, T.light - .05]
function hand(t) { let p = HAND[0].slice(1); for (let i = 1; i < HAND.length; i++) { const [at, x, y] = HAND[i], len = Math.max(.02, Math.min(.75, at - HAND[i - 1][0])); if (t < at - len) break; const k = both(run(t, at - len, len)); p = [mix(p[0], x, k), mix(p[1], y, k) - (at === T.arrowEnd ? 0 : Math.sin(k * Math.PI) * 10)] } return p }

// The small numbered labels, and the keys as they are pressed.
const LABELS = [[T.two + .1, T.ask - .05, 1, 'Two folders, one window'], [T.ask + .1, T.words - .1, 2, 'Just ask for it'], [T.words + .05, T.got - .1, 2, 'Search the words inside'], [T.got + .05, T.look - .05, 2, 'Paste a path, go there'],
  [T.look + .1, T.plan - .15, 3, 'Tools for every file'], [T.plan, T.hide - 1.15, 4, 'Mark Up'], [T.disk + .1, T.themes - .05, 5, 'See your disk, clear it'], [T.themes + .1, T.light - .05, 6, 'Pick your look: Filo'], [T.light + .1, T.glass - .05, 6, 'Pick your look: Default'], [T.glass + .1, T.end, 6, 'Pick your look: Night Glass']]
const KEYS = [[T.m, ['⌘', 'M']], [T.f, ['⌘', 'F']], [T.paste, ['⌘', 'V'], T.paste - .4, Math.min(.95, T.there - T.paste - .62)], [T.there, ['↩']]]

function pointer(c, x, y, click) {
  if (click > 0 && click < 1) faded(c, 1 - click, () => { c.lineWidth = 7; c.strokeStyle = PINK; c.beginPath(); c.arc(x, y, 10 + out(click) * 52, 0, 7); c.stroke() })
  c.save(); c.translate(x, y); const k = 1.05 * (1 - .15 * Math.sin(clamp(click * 2.4) * Math.PI)); c.scale(k, k); c.beginPath(); [[0, 0], [0, 62], [15, 49], [25, 73], [37, 68], [27, 45], [47, 45]].forEach(([a, b], i) => i ? c.lineTo(a, b) : c.moveTo(a, b)); c.closePath()
  c.shadowColor = '#0006'; c.shadowBlur = 12; c.shadowOffsetY = 6; c.lineJoin = 'round'; c.lineWidth = 8; c.strokeStyle = '#fff'; c.stroke(); c.shadowColor = '#0000'; c.fillStyle = INK; c.fill(); c.restore()
}
function label(c, t, [from, to, n, s]) {
  const p = out(run(t, from, .45)) * (1 - both(run(t, to - .22, .22))); if (p <= 0) return
  c.font = '600 50px Rubik'; const w = c.measureText(s).width + (n ? 148 : 84), x = 60, y = 930 + (1 - p) * 60
  faded(c, p, () => { c.shadowColor = '#0005'; c.shadowBlur = 30; c.shadowOffsetY = 10; c.fillStyle = '#171215'; box(c, x, y, w, 98, 49); c.fill(); c.shadowColor = '#0000'; if (n) { c.fillStyle = PINK; c.beginPath(); c.arc(x + 51, y + 49, 32, 0, 7); c.fill(); text(c, String(n), x + 51, y + 65, 44, { weight: 700, color: '#fff', align: 'center' }) } text(c, s, x + (n ? 102 : 42), y + 66, 50, { color: '#fff' }) })
}
function keys(c, t, [when, caps, first = when - .4, hold = .95]) {
  const p = pop(run(t, first, .3)) * (1 - both(run(t, when + hold, .2))); if (p <= 0) return
  const d = run(t, when - .06, .34), down = d > 0 && d < 1 ? Math.sin(d * Math.PI) : 0, size = 132, gap = 18, w = caps.length * size + (caps.length - 1) * gap, x = W - 70 - w, y = 860
  about(c, x + w / 2, y + size / 2, p, () => caps.forEach((s, i) => { const kx = x + i * (size + gap); c.save(); c.shadowColor = '#0006'; c.shadowBlur = 34; c.shadowOffsetY = 14; c.fillStyle = '#c9bfc1'; box(c, kx, y + 12, size, size, 30); c.fill(); c.restore(); c.fillStyle = PAPER; box(c, kx, y + 11 * down, size, size, 30); c.fill(); c.lineWidth = 2; c.strokeStyle = '#0002'; c.stroke(); text(c, s, kx + size / 2, y + 11 * down + 90, 70, { align: 'center' }) }))
}

// ---- the real app
const SYS = '-apple-system, sans-serif'
const HIKE = [806, 166, 388, 156]
function shot(c, name) {
  c.imageSmoothingQuality = 'high'; c.drawImage(pics[name], 0, 0, WW, WH)
  // A window can't photograph a playing video or the light selection by itself: they are put in from the same files.
  if (name === 'v2') { const h = HIKE[3], w = h * 16 / 9; c.drawImage(pics.hike, HIKE[0] + (HIKE[2] - w) / 2, HIKE[1], w, h) }
  if (name === 'light') { c.fillStyle = '#e1e1e1'; c.fillRect(8, 365, 200, 32); c.fillStyle = '#c9c9cb'; box(c, 10, 367, 193, 27, 7); c.fill(); c.drawImage(pics.light, 42 * 3, 344 * 3, 20 * 3, 20 * 3, 42, 370, 20, 20); text(c, 'Weeken…n Lisbon', 66, 385, 13, { weight: 600, color: '#1d1d1f', face: SYS }) }
}
const now = (list, t) => { let i = list.length - 1; while (i > 0 && list[i][0] > t) i--; return i }
function app(c, t) {
  const i = now(APP, t), [at, name, fade] = APP[i]
  if (fade && t < at + fade && i) { shot(c, APP[i - 1][1]); faded(c, both(run(t, at, fade)), () => shot(c, name)) } else shot(c, name)
  const ring = (x, y, w, h, from, to) => faded(c, run(t, from, .2) * (1 - run(t, to, .2)), () => { const p = mix(1.05, 1, pop(run(t, from, .4))); about(c, x + w / 2, y + h / 2, p, () => { c.lineWidth = 4; c.strokeStyle = PINK; box(c, x, y, w, h, 14); c.stroke() }) })
  ring(610, 97, 121, 104, T.drop + .3, T.ask - .1); ring(537, 272, 121, 100, T.there + .3, T.look - .05)
  ring(809, 470, 387, 82, T.tools, T.rename - .25)
}
/** What lies over the window: the file on its way, and Mark Up. */
function over(c, t) {
  if (t >= T.grab && t < T.drop + .2) { const [x, y] = hand(t), p = run(t, T.grab, .15) * (1 - run(t, T.drop, .2)); faded(c, p * .9, () => { c.shadowColor = '#0007'; c.shadowBlur = 40; c.shadowOffsetY = 16; c.drawImage(pics['art-belem'], x - 52, y - 40, 107, 72) }) }
  const p = pop(run(t, T.mark + .05, .35)) * (1 - both(run(t, T.disk - .1, .25))); if (p <= 0) return
  faded(c, clamp(p) * .3, () => { c.fillStyle = '#1a0a10'; box(c, 0, 0, WW, WH, 13); c.fill() })
  faded(c, clamp(p * 1.4), () => about(c, MX + MW * MS / 2, MY + MH * MS / 2, mix(.9, 1, p), () => { c.save(); c.shadowColor = '#000a'; c.shadowBlur = 90; c.shadowOffsetY = 34; c.fillStyle = '#fff'; box(c, MX, MY, MW * MS, MH * MS, 12); c.fill(); c.restore(); c.save(); box(c, MX, MY, MW * MS, MH * MS, 12); c.clip(); c.drawImage(pics[MARK[now(MARK, t)][1]], MX, MY, MW * MS, MH * MS); c.restore() }))
}
/** The window under the camera; `extra` moves and shrinks it as a whole. */
function scene(c, t, draw, { dy = 0, scale = 1, light = 1 } = {}) {
  let [cx, cy, z] = glide(CAMERA, t); const k = FIT * z * scale, vw = W / k, vh = H / k
  cx = vw > WW + 40 ? WW / 2 : clamp(cx, vw / 2 - 20, WW + 20 - vw / 2); cy = vh > WH + 30 ? WH / 2 : clamp(cy, vh / 2 - 15, WH + 15 - vh / 2)
  c.save(); c.translate(W / 2, H / 2 + dy); c.scale(k, k); c.translate(-cx, -cy); c.save(); c.shadowColor = 'rgba(20,4,10,.5)'; c.shadowBlur = 70 * k; c.shadowOffsetY = 24 * k; c.fillStyle = '#fff'; box(c, 0, 0, WW, WH, 13); c.fill(); c.restore()
  c.save(); box(c, 0, 0, WW, WH, 13); c.clip(); draw(c, t); c.restore(); box(c, 0, 0, WW, WH, 13); c.lineWidth = 1; c.strokeStyle = '#0003'; c.stroke(); over(c, t); c.restore()
  return (x, y) => [W / 2 + (x - cx) * k, H / 2 + dy + (y - cy) * k]
}

export function drawFilm(c, t) {
  c.reset(); let d = DESK.length - 1; while (DESK[d][0] > t) d--; if (d && t < DESK[d][0] + .6) { desk(c, DESK[d - 1][1], t); faded(c, both(run(t, DESK[d][0], .6)), () => desk(c, DESK[d][1], t)) } else desk(c, DESK[d][1], t)
  const p = out(run(t, T.meet, .9)), e = both(run(t, T.end, .8)), to = scene(c, t, app, { dy: (1 - p) * 1200 + e * 640, scale: mix(1, .9, e) })
  if (t > T.grab - 1.2 && t < T.end) { const [x, y] = hand(t), near = CLICKS.find((k) => t >= k - .02 && t < k + .45), held = t >= T.grab && t < T.drop ? .2 : 0; faded(c, run(t, T.grab - 1.1, .3) * (1 - run(t, T.end - .35, .25)), () => pointer(c, ...to(x, y), near === undefined ? held : run(t, near, .45))) }
  // Its name, when it comes in.
  const n = out(run(t, T.meet + .35, .5)) * (1 - both(run(t, T.two - .2, .25))); faded(c, n, () => { const y = 838 + (1 - n) * 70; c.save(); c.shadowColor = '#0006'; c.shadowBlur = 40; c.shadowOffsetY = 14; c.fillStyle = '#171215'; box(c, 60, y, 830, 184, 46); c.fill(); c.restore(); c.drawImage(pics.icon, 84, y + 18, 148, 148); text(c, 'Meet FiloFinder', 256, y + 114, 76, { weight: 700, color: '#fff' }) })
  for (const l of LABELS) label(c, t, l); for (const k of KEYS) keys(c, t, k)
  if (t > T.end) { about(c, W / 2, 170, pop(run(t, T.end + .2, .5)), () => c.drawImage(pics.icon, W / 2 - 112, 58, 224, 224)); const p = out(run(t, T.mac - .15, .55)); faded(c, p, () => text(c, 'Free for your Mac.', W / 2, 424 + (1 - p) * 50, 138, { weight: 800, color: '#fff', align: 'center' }))
    c.font = '600 60px Rubik'; const w = c.measureText('filofinder.bipul.site').width + 120; about(c, W / 2, 550, pop(run(t, T.site, .45)), () => { c.fillStyle = '#171215'; box(c, (W - w) / 2, 484, w, 128, 64); c.fill(); text(c, 'filofinder.bipul.site', W / 2, 569, 60, { color: '#fff', align: 'center' }) }) }
}
export async function ready() {
  const files = [...new Set([...APP, ...MARK].map((a) => a[1]))].map((n) => n + '.png').concat(['hike.png', 'icon.png'], ['art-belem.jpg'])
  await Promise.all(files.map(async (f) => { const i = new Image(); i.src = 'shots/' + f; await i.decode(); pics[f.split('.')[0]] = await createImageBitmap(i) }))
  await Promise.all([500, 600, 700, 800].map((w) => document.fonts.load(`${w} 60px Rubik`)))
}
export { T, END }
