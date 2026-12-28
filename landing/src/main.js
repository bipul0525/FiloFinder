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

// The three looks.
const tabs = $$('[role=tab]')
const pick = (t) => tabs.forEach((x) => { const on = x === t; x.setAttribute('aria-selected', on); x.tabIndex = on ? 0 : -1; $('#' + x.getAttribute('aria-controls')).hidden = !on })
tabs.forEach((t, i) => {
  t.addEventListener('click', () => pick(t))
  t.addEventListener('keydown', (e) => { const d = { ArrowRight: 1, ArrowLeft: -1 }[e.key]; if (d) { const n = tabs[(i + d + tabs.length) % tabs.length]; pick(n); n.focus() } })
})

$$('.copy').forEach((b) => b.addEventListener('click', async () => {
  try { await navigator.clipboard.writeText(b.previousElementSibling.textContent); b.textContent = 'Copied' }
  catch { getSelection().selectAllChildren(b.previousElementSibling); b.textContent = 'Press ⌘C' }
  setTimeout(() => { b.textContent = 'Copy' }, 1800)
}))
