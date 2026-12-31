// Everything here is an extra: the words, the pictures and the commands are in the page.
const $ = (s, el = document) => el.querySelector(s), $$ = (s, el = document) => [...el.querySelectorAll(s)]
const story = $('.story'), canvas = $('.story canvas'), steps = $$('.step'), bar = $('.bar'), typed = $('#typed')
const calm = matchMedia('(prefers-reduced-motion: reduce)').matches
const live = !calm && !!document.createElement('canvas').getContext('webgl2')
const query = typed.textContent
let scene

function onScroll() {
  const r = story.getBoundingClientRect()
  bar.classList.toggle('solid', r.bottom < 60)
  if (!live) return
  const x = Math.min(1, Math.max(0, -r.top / (r.height - innerHeight))) * (steps.length - 1), now = Math.round(x)
  steps.forEach((s, i) => { s.classList.toggle('on', i === now); s.inert = i !== now })
  typed.textContent = query.slice(0, Math.round(Math.min(1, Math.max(0, (x - 0.55) / 0.35)) * query.length))
  scene?.to(x)
}
if (live) story.classList.add('live')
addEventListener('scroll', onScroll, { passive: true })
addEventListener('resize', onScroll)
onScroll()

// The picture of the folder is only for a browser that can't show the real one.
const picture = () => { story.classList.remove('live'); steps.forEach((s) => { s.inert = false }); typed.textContent = query; canvas.insertAdjacentHTML('beforebegin', $('.stage noscript').textContent) }
if (live) {
  // Straight away: the scene is already on its way (see the preloads in the page).
  import('./scene.js').then((m) => m.start(canvas)).then((made) => {
    scene = made
    onScroll(); scene.draw(performance.now()); canvas.classList.add('ready')
    let seen = false
    const go = () => scene.run(seen && !document.hidden)
    new IntersectionObserver(([e]) => { seen = e.isIntersecting; go() }).observe(story)
    document.addEventListener('visibilitychange', go)
  }).catch((e) => { console.warn('The 3D folder did not start; a picture stands in.', e); picture() })
} else picture()

// The film: nothing of it is loaded before somebody asks for it.
const film = $('.film video'), play = $('.play')
film.controls = false; play.hidden = false
const roll = () => film.play().catch(() => { film.controls = true; play.hidden = true })
film.addEventListener('play', () => { const had = document.activeElement === play; film.controls = true; if (had) film.focus({ preventScroll: true }); play.hidden = true })
play.addEventListener('click', roll)
$$('a[href="#film"]').forEach((a) => a.addEventListener('click', roll))

// The three looks.
const tabs = $$('[role=tab]')
const pick = (t) => tabs.forEach((x) => { const on = x === t; x.setAttribute('aria-selected', on); x.tabIndex = on ? 0 : -1; $('#' + x.getAttribute('aria-controls')).hidden = !on })
tabs.forEach((t, i) => {
  t.addEventListener('click', () => pick(t))
  t.addEventListener('keydown', (e) => { const d = { ArrowRight: 1, ArrowLeft: -1 }[e.key]; if (d) { const n = tabs[(i + d + tabs.length) % tabs.length]; pick(n); n.focus() } })
})

// The warning comes minutes after the download: whoever starts one is shown the way past it now.
$$('a[href="/get/mac"]').forEach((a) => a.addEventListener('click', () => {
  $('#coming').textContent = 'Your download has started. Next: step 2.'
  $('#coming').className = 'small now'
  setTimeout(() => $('#install').scrollIntoView(), 400)
}))

// What GitHub counts. No answer: no numbers.
const el = (tag, text, more) => Object.assign(document.createElement(tag), { textContent: text }, more)
const series = (v) => v.version.split('.').slice(0, 2).join('.')
const say = (n) => n.toLocaleString('en'), some = (n, one, many = one + 's') => `${n === 1 ? one : many}`
fetch('/numbers').then((r) => { if (!r.ok) throw r.status; return r.json() }).then(({ downloads, stars, clones, visits, versions }) => {
  const facts = [
    [downloads, some(downloads, 'download'), 'all versions together'],
    clones && [clones.count, some(clones.count, 'clone') + ' of the code', `in 14 days, by ${say(clones.people)} ${some(clones.people, 'person or robot', 'people and robots')}`],
    visits && [visits.people, some(visits.people, 'visitor') + ' on GitHub', 'in 14 days'],
    [stars, some(stars, 'star'), 'on GitHub'],
  ].filter(Boolean)
  $('#tally').replaceChildren(...facts.map(([n, what, when]) => { const box = el('div', ''), dt = el('dt', what); dt.append(el('small', when)); box.append(dt, el('dd', say(n))); return box }))
  // One line for 0.2 with all of 0.2.0 to 0.2.5 in it; a click opens it.
  const day = (on) => new Date(on).toLocaleDateString('en', { day: 'numeric', month: 'short', year: 'numeric' })
  const groups = Object.entries(Object.groupBy?.(versions, series) ?? versions.reduce((all, v) => { (all[series(v)] ??= []).push(v); return all }, {}))
    .map(([name, list]) => ({ name, list, all: list.reduce((sum, v) => sum + v.dmg + v.zip, 0) })).sort((a, b) => b.name.localeCompare(a.name, 'en', { numeric: true }))
  const most = Math.max(1, ...groups.map((g) => g.all))
  const line = (name, when, count, more) => {
    const row = el('tr', '', more), n = el('td', ''), bar = el('i', ''), th = el('th', '', { scope: 'row' })
    bar.style.width = `${count / most * 100}%`
    n.append(bar, el('b', say(count))); th.append(name); row.append(th, el('td', when), n)
    return row
  }
  $('#versions').replaceChildren(...groups.flatMap(({ name, list, all }) => {
    if (list.length === 1) return [line(name, day(list[0].on), all)]
    const button = el('button', name, { type: 'button' }), parts = list.map((v) => line(v.version, day(v.on), v.dmg + v.zip, { className: 'part', hidden: true }))
    button.setAttribute('aria-expanded', false)
    const head = line(button, `${list.length} versions`, all, { className: 'group' })
    // The whole line is the target; the button is for the keyboard and for screen readers.
    head.addEventListener('click', () => { const open = parts[0].hidden; parts.forEach((p) => { p.hidden = !open }); button.setAttribute('aria-expanded', open) })
    return [head, ...parts]
  }))
  $('#numbers').hidden = false
}).catch(() => {})

// A note to my Telegram, through the message box of bipul.site. Nobody has to say who they are.
const note = $('#note'), words = $('#words'), reach = $('#reach'), sent = $('#sent'), go = note.querySelector('[type=submit]')
note.hidden = false
const label = () => { go.textContent = reach.value.trim() ? 'Send' : 'Send anonymously' }
reach.addEventListener('input', label)
note.querySelectorAll('.starts button').forEach((b) => b.addEventListener('click', () => {
  if (!words.value.includes(b.textContent)) words.value = words.value.trim() ? `${words.value.trimEnd()}\n${b.textContent}` : b.textContent
  words.focus(); words.setSelectionRange(words.value.length, words.value.length)
}))
note.addEventListener('submit', async (e) => {
  e.preventDefault()
  if (go.disabled) return
  if (!words.value.trim()) return words.focus()
  go.disabled = true; go.textContent = 'Sending'
  let status = 0
  try {
    const r = await fetch('https://bipul.site/api/contact', { method: 'POST', headers: { 'content-type': 'application/json' }, signal: AbortSignal.timeout?.(20e3),
      body: JSON.stringify({ name: 'FiloFinder page', message: words.value.trim(), contact: reach.value.trim(), website: note.elements.website.value }) })
    status = r.status
    if (status === 200 && (await r.json()).delivered !== 'telegram') status = 0
  } catch { status = 0 }
  go.disabled = false
  if (status === 200) { note.reset(); sent.textContent = 'Sent. It is on my phone now. Thank you!' }
  else if (status === 429) sent.textContent = 'That is a lot of messages. Please try again in an hour.'
  else { sent.textContent = 'That didn’t go through. Your words are still here: try again, or send an '; sent.append(el('a', 'email', { href: 'mailto:bipul0525@gmail.com?subject=FiloFinder' }), '.') }
  label()
})

$$('.copy').forEach((b) => b.addEventListener('click', async () => {
  try { await navigator.clipboard.writeText(b.previousElementSibling.textContent); b.textContent = 'Copied' }
  catch { getSelection().selectAllChildren(b.previousElementSibling); b.textContent = 'Press ⌘C' }
  setTimeout(() => { b.textContent = 'Copy' }, 1800)
}))
