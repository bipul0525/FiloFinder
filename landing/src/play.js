// "Find three lost things": 100,000 made-up files, searched here in the page with the same plain
// words the app understands, and moved with the same keys. main.js loads it when the section is near.
const $ = (s) => document.querySelector(s)
const box = $('#play'), input = $('#q'), list = $('#hits'), said = $('#said'), told = $('#told'), keys = { x: $('#cut'), v: $('#paste') }, pal = $('#pal'), goals = [...document.querySelectorAll('#lost button')], done = $('#won')
const calm = matchMedia('(prefers-reduced-motion: reduce)').matches

// ---- the files
const TOTAL = 100000, KB = 1e3, MB = 1e6, GB = 1e9
let seed = 28
const rnd = () => ((seed = (seed * 16807) % 2147483647) - 1) / 2147483646
const any = (a) => a[Math.floor(rnd() * a.length)], pad = (n, w = 2) => String(n).padStart(w, '0')
const WORD = 'harbour garden invoice budget summer report orchard kitchen lantern river contract winter meeting recipe castle ticket receipt sketch poster island market forest concert holiday wedding balcony notebook studio bridge museum'.split(' ')
const DATA = 'users events orders sensors clicks weather trips prices genomes stars tweets sales'.split(' '), CODE = 'index parser router cache schema worker utils config auth queue render server'.split(' ')
// [kind, where, smallest, largest, name]
const MAKE = [
  ['Pictures', 'Pictures', 1 * MB, 9 * MB, () => `IMG_${pad(Math.floor(rnd() * 9999), 4)}.HEIC`],
  ['Pictures', 'Pictures', 1 * MB, 9 * MB, () => `${any(WORD)} ${any(WORD)}.jpg`],
  ['Pictures', 'Desktop', 200 * KB, 4 * MB, () => `Screenshot ${2020 + Math.floor(rnd() * 7)}-${pad(1 + Math.floor(rnd() * 12))}-${pad(1 + Math.floor(rnd() * 28))}.png`],
  ['PDFs', 'Downloads', 80 * KB, 14 * MB, () => `${any(WORD)}-${any(WORD)}-${Math.floor(rnd() * 900)}.pdf`],
  ['PDFs', 'Documents', 80 * KB, 14 * MB, () => `${any(WORD)} ${2016 + Math.floor(rnd() * 11)}.pdf`],
  ['Documents', 'Documents', 20 * KB, 3 * MB, () => `${any(WORD)} ${any(['draft', 'notes', 'final', 'final 2', 'plan'])}.docx`],
  ['Data', 'Projects', 1 * MB, 3 * GB, () => `${any(DATA)}_${pad(Math.floor(rnd() * 999), 3)}.${any(['parquet', 'csv', 'jsonl', 'sqlite'])}`],
  ['Code', 'Projects', 1 * KB, 90 * KB, () => `${any(CODE)}${any(['', '.test', '_v2', '.old'])}.${any(['ts', 'rs', 'py', 'go', 'swift', 'js'])}`],
  ['Code', 'Projects', 1 * KB, 90 * KB, () => `${any(CODE)}-${any(CODE)}.${any(['ts', 'rs', 'py', 'go', 'swift', 'js'])}`],
  ['Music', 'Music', 3 * MB, 40 * MB, () => `${any(WORD)} ${any(['live', 'demo', 'remix', 'take 3'])}.mp3`],
  ['Videos', 'Movies', 20 * MB, 4 * GB, () => `${any(WORD)} ${any(['clip', 'cut', 'trip'])} ${Math.floor(rnd() * 99)}.mp4`],
]
const names = [], low = [], kind = [], place = [], size = [], age = []
const add = (n, k, p, s, a) => { names.push(n); low.push(n.toLowerCase()); kind.push(k); place.push(p); size.push(s); age.push(a) }
function fill() {
  add('Lisbon tram 28.jpg', 'Pictures', 'Pictures', 6.2 * MB, 412)
  add('screen recording FINAL final.mov', 'Videos', 'Movies', 38 * GB, 803)
  while (names.length < TOTAL) { const [k, p, lo, hi, name] = any(MAKE); add(name(), k, p, lo * (hi / lo) ** rnd(), Math.floor(rnd() ** 2 * 2200)) }
}

// ---- the words, read as the app reads them (core/filofinder-core/src/index/search.rs)
const KINDS = { Pictures: 'picture photo image', PDFs: 'pdf', Documents: 'document doc', Data: '', Code: 'code', Music: 'song music', Videos: 'video movie' }
const kindOf = (w) => Object.keys(KINDS).find((k) => KINDS[k] && KINDS[k].split(' ').includes(w.replace(/s$/, '')))
const UNIT = { kb: KB, mb: MB, gb: GB, tb: 1e12 }, SPAN = { week: 7, month: 30, year: 365 }
function read(text) {
  const w = text.toLowerCase().split(/\s+/).filter(Boolean), f = { chips: [], rest: [] }
  const sentence = w.length > 1 && w.some((x) => /^(in|from|over|under|larger|bigger|smaller|today|yesterday|this|last)$/.test(x))
  for (let i = 0; i < w.length; i++) {
    const a = w[i], b = w[i + 1] ?? '', k = sentence && kindOf(a)
    if (!sentence) f.rest.push(a)
    else if (k) { f.kind = k; f.chips.push(k) }
    else if (a === 'today') { f.to = 0; f.chips.push('Today') }
    else if (a === 'yesterday') { f.from = f.to = 1; f.chips.push('Yesterday') }
    else if ((a === 'this' || a === 'last') && SPAN[b]) { const d = SPAN[b]; f.from = a === 'this' ? 0 : d; f.to = a === 'this' ? d - 1 : 2 * d - 1; f.chips.push(`${a[0].toUpperCase()}${a.slice(1)} ${b}`); i++ }
    else if (/^(over|under|larger|bigger|smaller)$/.test(a)) {
      if (b === 'than') i++
      const m = `${w[i + 1] ?? ''}${w[i + 2] ?? ''}`.match(/^(\d+(?:\.\d+)?)(kb|mb|gb|tb)/)
      if (m) { const less = a === 'under' || a === 'smaller'; f[less ? 'max' : 'min'] = m[1] * UNIT[m[2]]; f.chips.push(`${less ? 'Under' : 'Over'} ${m[1]} ${m[2].toUpperCase()}`); i += /[a-z]/.test(w[i + 1]) ? 1 : 2 }
    } else if (a === 'in' && b) { const p = ['Pictures', 'Desktop', 'Downloads', 'Documents', 'Projects', 'Music', 'Movies'].find((x) => x.toLowerCase() === b); if (p) { f.place = p; f.chips.push(`In ${p}`) } i++ }
    else if (a !== 'from' && a !== 'in') f.rest.push(a)
  }
  return f
}
const gone = new Set()
function search(text) {
  const f = read(text), t = f.rest, start = performance.now(), best = [], good = [], fair = []
  let count = 0
  for (let i = 0; i < TOTAL; i++) {
    if (f.kind && kind[i] !== f.kind) continue
    if (f.place && place[i] !== f.place) continue
    if (f.min && size[i] < f.min) continue
    if (f.max && size[i] > f.max) continue
    if (f.to !== undefined && age[i] > f.to) continue
    if (f.from && age[i] < f.from) continue
    let at = 0
    for (let j = 0; j < t.length && at >= 0; j++) { const p = low[i].indexOf(t[j]); at = p < 0 ? -1 : j ? at : p }
    if (at < 0 || gone.has(i)) continue
    count++
    const to = at === 0 ? best : low[i][at - 1] === ' ' ? good : fair
    if (to.length < 60) to.push(i)
  }
  const ms = performance.now() - start
  const top = [...best, ...good, ...fair]
  if (f.min) top.sort((a, b) => size[b] - size[a])
  return { f, count, ms, top: top.slice(0, 6) }
}

// ---- what is on the screen
const amount = (b) => b >= GB ? `${(b / GB).toFixed(b < 10 * GB ? 1 : 0)} GB` : b >= MB ? `${(b / MB).toFixed(b < 10 * MB ? 1 : 0)} MB` : `${Math.max(1, Math.round(b / KB))} KB`
const ago = (d) => d === 0 ? 'today' : d === 1 ? 'yesterday' : d < 60 ? `${d} days ago` : d < 730 ? `${Math.round(d / 30)} months ago` : `${Math.floor(d / 365)} years ago`
const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text !== undefined) e.textContent = text; return e }
let hits = [], at = 0, held = null, put = [], last = '', first = 0, tell = 0
const say = (words) => { clearTimeout(tell); tell = setTimeout(() => { told.textContent = words }, 500) }

function name(i, words) {
  const e = el('span', 'n'), n = names[i], l = low[i], marks = words.map((w) => [l.indexOf(w), w.length]).filter(([p]) => p >= 0).sort((a, b) => a[0] - b[0])
  let p = 0
  for (const [s, len] of marks) { if (s < p) continue; e.append(n.slice(p, s), el('mark', '', n.slice(s, s + len))); p = s + len }
  e.append(n.slice(p)); return e
}
function show() {
  if (!done.hidden) { done.hidden = true; list.hidden = false }
  const text = input.value.trim()
  if (!text) { hits = []; list.replaceChildren(); said.textContent = `${TOTAL.toLocaleString('en')} files in here. Type to look.`; input.removeAttribute('aria-activedescendant'); return mood() }
  const r = search(text); hits = r.top; at = Math.min(at, Math.max(0, hits.length - 1))
  list.replaceChildren(...hits.map((i, row) => {
    const li = el('li'); li.id = `hit${row}`; li.setAttribute('role', 'option'); li.setAttribute('aria-selected', row === at); if (i === held) li.className = 'held'
    li.append(name(i, r.f.rest), el('span', 'w', place[i]), el('span', 's', amount(size[i])), el('span', 'd', ago(age[i])))
    li.addEventListener('pointerdown', (ev) => { if (ev.pointerType === 'mouse') ev.preventDefault() })
    li.addEventListener('click', () => { at = row; show() })
    return li
  }))
  if (hits.length) input.setAttribute('aria-activedescendant', `hit${at}`); else input.removeAttribute('aria-activedescendant')
  const read = r.f.chips.length ? `Read as: ${r.f.chips.join(', ')}. ` : ''
  const found = r.count ? `${r.count.toLocaleString('en')} of ${TOTAL.toLocaleString('en')} files` : 'Nothing by that name'
  said.textContent = `${read}${found}, in ${r.ms < 0.1 ? 'under 0.1' : r.ms.toFixed(1)} ms in your browser.`
  say(`${read}${found}.`); mood()
}

// The folder watches the row you are on, shuts its eyes when there is nothing to see, and opens for a file.
const glints = pal.querySelectorAll('.glint'), eyes = pal.querySelector('.eyes')
function gaze(x, y) { const r = pal.getBoundingClientRect(), a = Math.atan2(y - r.top - r.height * 0.5, x - r.left - r.width * 0.6); glints.forEach((g) => { g.style.transform = `translate(${Math.cos(a) * 48}px, ${Math.sin(a) * 76}px)` }) }
function mood() {
  const row = list.children[at], r = (row ?? input).getBoundingClientRect()
  eyes.classList.toggle('shut', !!input.value.trim() && !hits.length && done.hidden)
  gaze(row ? r.left + 60 : r.left + 60 + input.value.length * 9, r.top + r.height / 2)
}
const once = (e, cls) => { e.classList.remove(cls); void e.getBoundingClientRect(); e.classList.add(cls); setTimeout(() => e.classList.remove(cls), 700) }

// ---- cut, paste, undo
let won = false
const LOST = [(i) => i === 0, (i) => kind[i] === 'PDFs' && place[i] === 'Downloads' && age[i] < 30, (i) => i === 1]
const TYPE = ['tram', 'pdfs in downloads this month', 'videos over 10 gb']
function tick() {
  goals.forEach((g, k) => { const on = put.some(LOST[k]); if (on && g.dataset.on !== 'true') once(g, 'pop'); g.dataset.on = on; g.querySelector('.state').textContent = on ? ', found' : ''; g.querySelector('.state').className = 'state unseen'; g.querySelector('.state').hidden = !on })
  keys.x.disabled = !hits.length; keys.v.disabled = held === null
  if (!won && goals.every((g) => g.dataset.on === 'true')) {
    won = true; list.hidden = true; input.value = ''; hits = []; keys.x.disabled = true; said.textContent = 'Search again, or press ⌘Z to take the last one out.'
    const s = Math.max(1, Math.round((performance.now() - first) / 1000))
    $('#took').textContent = s < 120 ? `All three, in ${s} seconds.` : 'All three. Nothing stays lost.'
    done.hidden = false; eyes.classList.remove('shut'); once(pal, 'hop'); say($('#took').textContent)
  }
}
function cut() { if (!hits.length) return; held = hits[at]; last = 'cut'; press('x'); show(); tick(); say(`${names[held]} is cut. Paste it in the folder.`) }
function paste() {
  if (held === null) return
  const i = held, row = list.children[hits.indexOf(i)]
  press('v'); held = null; last = 'paste'
  if (row && !calm) {
    const a = row.getBoundingClientRect(), b = pal.getBoundingClientRect(), fly = el('span', 'fly', names[i])
    Object.assign(fly.style, { left: `${a.left}px`, top: `${a.top}px` }); document.body.append(fly)
    fly.animate([{ transform: 'none', opacity: 1 }, { transform: `translate(${(b.left + b.width / 2 - a.left) * 0.6}px, ${b.top - a.top - 60}px) scale(.9)`, opacity: 1, offset: 0.6 }, { transform: `translate(${b.left + b.width * 0.35 - a.left}px, ${b.top + b.height * 0.35 - a.top}px) scale(.2)`, opacity: 0 }], { duration: 520, easing: 'cubic-bezier(.4, 0, .3, 1)' }).onfinish = () => fly.remove()
  }
  gone.add(i); put.push(i); once(pal, 'gulp'); show(); tick(); say(`${names[i]} is in the folder.`)
}
function undo() {
  if (last === 'cut') held = null
  else if (put.length) gone.delete(put.pop())
  last = put.length ? 'paste' : ''; show(); tick()
}
const press = (k) => once(keys[k], 'down')

input.addEventListener('input', () => { first ||= performance.now(); at = 0; held = null; last = ''; show(); tick() })
box.addEventListener('keydown', (ev) => {
  const cmd = ev.metaKey || ev.ctrlKey, k = ev.key.toLowerCase(), marked = document.activeElement === input && input.selectionStart !== input.selectionEnd
  if (!cmd && (k === 'arrowdown' || k === 'arrowup') && hits.length) { at = (at + (k === 'arrowdown' ? 1 : hits.length - 1)) % hits.length; show() }
  else if (!cmd && k === 'escape' && input.value) { input.value = ''; show(); tick() }
  else if (cmd && k === 'x' && !marked && hits.length) cut()
  else if (cmd && k === 'v' && held !== null) paste()
  else if (cmd && k === 'z' && !ev.shiftKey && last) undo()
  else return
  ev.preventDefault()
})
keys.x.addEventListener('click', cut); keys.v.addEventListener('click', paste)
let typing = 0
goals.forEach((g, k) => g.addEventListener('click', () => {
  clearInterval(typing); first ||= performance.now(); held = null; last = ''; at = 0
  const text = TYPE[k]; let n = calm ? text.length : 1
  const step = () => { input.value = text.slice(0, n); show(); tick(); if (n++ >= text.length) clearInterval(typing) }
  step(); if (!calm) typing = setInterval(step, 38)
  if (matchMedia('(hover: hover)').matches) input.focus({ preventScroll: true })
}))
input.addEventListener('pointerdown', () => clearInterval(typing)); input.addEventListener('keydown', () => clearInterval(typing))
if (!calm) box.addEventListener('pointermove', (ev) => { if (!input.value) gaze(ev.clientX, ev.clientY) }, { passive: true })

fill(); input.disabled = false; goals.forEach((g) => { g.disabled = false }); show(); tick()
