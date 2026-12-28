// The folder from the app's icon, and the files it looks after. The page works without this file;
// it is loaded after the text (see main.js). `to(x)` moves through the story: 0 files adrift,
// 1 found, 2 stacked by size, 3 the leftovers go in the bin, 4 everything put away.
import {
  AmbientLight, CanvasTexture, Color, CylinderGeometry, DirectionalLight, ExtrudeGeometry, Group, HemisphereLight, InstancedMesh, LatheGeometry, Matrix4, Mesh,
  MeshBasicMaterial, MeshStandardMaterial, PCFShadowMap, PerspectiveCamera, PlaneGeometry, Quaternion, Euler, Scene, ShadowMaterial, Shape, ShapeGeometry,
  SphereGeometry, SRGBColorSpace, TorusGeometry, Vector2, Vector3, WebGLRenderer, BackSide, DoubleSide,
} from 'three'

const CORAL = '#fa3459', INK = '#0b090a', WHITE = '#fffdfd', YELLOW = '#ffcb3d', PLUM = '#7a1636'
const clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x))
const smooth = (x) => { x = clamp(x); return x * x * (3 - 2 * x) }
const mix = (a, b, t) => a + (b - a) * t
let seed = 7
const rnd = () => ((seed = (seed * 16807) % 2147483647) - 1) / 2147483646

// ---- shapes

// A closed shape through corners [x, y, radius], in the icon's own pixels (as in the app's FiloTheme.swift).
const S = 0.002, px = (x) => (x - 672) * S, py = (y) => (1222 - y) * S
function rounded(corners, convert = true) {
  const q = corners.map(([x, y, r]) => convert ? { x: px(x), y: py(y), r: r * S } : { x, y, r }), n = q.length, s = new Shape()
  q.forEach((c, i) => {
    const a = q[(i + n - 1) % n], b = q[(i + 1) % n]
    const u = new Vector2(a.x - c.x, a.y - c.y).normalize(), v = new Vector2(b.x - c.x, b.y - c.y).normalize()
    const angle = Math.acos(clamp(u.dot(v), -1, 1)), d = c.r / Math.tan(angle / 2), k = (4 / 3) * Math.tan((Math.PI - angle) / 4) * c.r
    const p = [c.x + u.x * d, c.y + u.y * d], e = [c.x + v.x * d, c.y + v.y * d]
    if (i) s.lineTo(...p); else s.moveTo(...p)
    s.bezierCurveTo(p[0] - u.x * k, p[1] - u.y * k, e[0] - v.x * k, e[1] - v.y * k, ...e)
  })
  s.closePath()
  return s
}
const solid = (shape, depth, bevel, seg = 5) => new ExtrudeGeometry(shape, { depth: depth - bevel * 2, bevelEnabled: true, bevelSize: bevel, bevelThickness: bevel, bevelOffset: -bevel, bevelSegments: seg, curveSegments: 14 }).translate(0, 0, bevel)

// ---- the pictures on the files

const CW = 256, CH = 328
function face(kind) {
  const c = document.createElement('canvas'); c.width = CW; c.height = CH
  const g = c.getContext('2d'), box = (x, y, w, h, r, col) => { g.fillStyle = col; g.beginPath(); g.roundRect(x, y, w, h, r); g.fill() }
  const lines = (y, n, col = '#0b090a22') => { for (let i = 0; i < n; i++) box(34, y + i * 30, [188, 170, 188, 120][i % 4], 12, 6, col) }
  g.fillStyle = { app: YELLOW, zip: YELLOW, sys: PLUM, log: PLUM }[kind] ?? WHITE; g.fillRect(0, 0, CW, CH)
  g.textAlign = 'center'
  if (kind === 'doc') { box(34, 40, 110, 22, 8, INK); lines(92, 7) }
  if (kind === 'pdf') { lines(40, 4); box(34, 190, 188, 92, 20, CORAL); g.fillStyle = WHITE; g.font = '800 62px Rubik, sans-serif'; g.fillText('PDF', CW / 2, 258) }
  if (kind === 'photo') {
    g.save(); g.beginPath(); g.roundRect(20, 20, 216, 288, 22); g.clip()
    const sky = g.createLinearGradient(0, 0, 0, CH); sky.addColorStop(0, '#ffb27a'); sky.addColorStop(1, '#ffe4c2'); g.fillStyle = sky; g.fillRect(0, 0, CW, CH)
    g.fillStyle = '#fff6d8'; g.beginPath(); g.arc(172, 92, 32, 0, 7); g.fill()
    for (const [y, col, a] of [[196, '#e98f73', 0], [236, '#b9465a', 2], [276, PLUM, 4]]) { g.fillStyle = col; g.beginPath(); g.moveTo(0, CH); for (let x = 0; x <= CW; x += 8) g.lineTo(x, y + 20 * Math.sin(x / 34 + a)); g.lineTo(CW, CH); g.fill() }
    g.restore()
  }
  if (kind === 'song') { box(20, 20, 216, 288, 22, '#ffd9df'); g.fillStyle = INK; for (const x of [92, 168]) { g.beginPath(); g.ellipse(x, 222, 27, 21, -0.3, 0, 7); g.fill() } g.fillRect(108, 102, 11, 122); g.fillRect(184, 88, 11, 136); g.beginPath(); g.moveTo(108, 102); g.lineTo(195, 84); g.lineTo(195, 116); g.lineTo(108, 134); g.fill() }
  if (kind === 'zip') { for (let i = 0; i < 9; i++) box(i % 2 ? 128 : 100, 16 + i * 22, 28, 16, 4, INK); box(98, 218, 60, 78, 16, INK); box(116, 254, 24, 28, 8, YELLOW) }
  if (kind === 'app') { box(58, 94, 140, 140, 36, INK); box(82, 118, 40, 40, 12, YELLOW); box(134, 118, 40, 40, 20, WHITE); box(82, 170, 92, 40, 14, CORAL) }
  if (kind === 'sys') { g.save(); g.translate(CW / 2, CH / 2); g.fillStyle = '#ffd9df'; for (let i = 0; i < 8; i++) { g.rotate(Math.PI / 4); g.beginPath(); g.roundRect(-15, -84, 30, 40, 8); g.fill() } g.beginPath(); g.arc(0, 0, 58, 0, 7); g.fill(); g.fillStyle = PLUM; g.beginPath(); g.arc(0, 0, 25, 0, 7); g.fill(); g.restore() }
  if (kind === 'log') { lines(44, 8, '#ffd9df99') }
  const t = new CanvasTexture(c); t.colorSpace = SRGBColorSpace; t.anisotropy = 8
  return t
}

const BODY = { app: YELLOW, zip: YELLOW, sys: PLUM, log: PLUM }
// Three stacks, as tall as the app's own Storage page says: your files 67 GB, apps 55, macOS 106.
const STACKS = [['photo', 'doc', 'pdf', 'photo', 'song', 'doc', 'photo', 'pdf', 'doc', 'photo', 'song'], ['app', 'zip', 'app', 'app', 'zip', 'app', 'zip', 'app', 'app'], ['sys', 'log', 'sys', 'sys', 'log', 'sys', 'log', 'sys', 'sys', 'log', 'sys', 'log', 'sys', 'sys', 'log', 'sys', 'log']]
const FOUND = 7 // the card the search is for: a PDF

export async function start(canvas, { still = false } = {}) {
  try { await document.fonts.load('800 40px Rubik') } catch {}
  const renderer = new WebGLRenderer({ canvas, antialias: true, powerPreference: 'high-performance', preserveDrawingBuffer: still })
  renderer.setClearColor(CORAL); renderer.shadowMap.enabled = true; renderer.shadowMap.type = PCFShadowMap
  const scene = new Scene(), camera = new PerspectiveCamera(28, 1, 0.1, 80)
  scene.add(new HemisphereLight('#ffffff', '#ffc2cc', 2.1), new AmbientLight('#ffffff', 0.55))
  const sun = new DirectionalLight('#ffffff', 1.9)
  sun.position.set(-3.5, 8, 6.5); sun.castShadow = true; sun.shadow.mapSize.set(2048, 2048); sun.shadow.radius = 5; sun.shadow.bias = -0.0006; sun.shadow.normalBias = 0.02
  Object.assign(sun.shadow.camera, { left: -7, right: 7, top: 7, bottom: -5, near: 1, far: 26 })
  scene.add(sun)
  const floor = new Mesh(new PlaneGeometry(80, 60), new ShadowMaterial({ color: '#8d0f2f', opacity: 0.34 }))
  floor.rotation.x = -Math.PI / 2; floor.receiveShadow = true; scene.add(floor)

  const ink = new MeshStandardMaterial({ color: '#000000', roughness: 0.42 }), white = new MeshStandardMaterial({ color: WHITE, roughness: 0.62 })
  const mesh = (g, m, parent, cast = true) => { const o = new Mesh(g, m); o.castShadow = cast; o.receiveShadow = true; parent.add(o); return o }

  // ---- the folder: a back with its flap, and a front that opens on the bottom edge
  const folder = new Group(), body = new Group(); folder.add(body); scene.add(folder)
  mesh(solid(rounded([[92, 150, 250], [668, 222, 150], [772, 369, 60], [1240, 330, 220], [1186, 1080, 185], [292, 1206, 210]]), 0.24, 0.07), ink, body).position.z = -0.42
  mesh(solid(rounded([[205, 229, 128], [622, 283, 105], [748, 470, 60], [1170, 470, 60], [1120, 900, 60], [300, 1000, 60]]), 0.09, 0.03), white, body).position.z = -0.215
  const front = new Group(); body.add(front)
  mesh(solid(rounded([[150, 432, 250], [1254, 315, 235], [1190, 1092, 185], [288, 1222, 215]]), 0.26, 0.09, 7), ink, front).position.z = 0.02
  mesh(solid(rounded([[239, 513, 165], [1185, 388, 170], [1133, 1034, 130], [366, 1136, 150]]), 0.16, 0.055, 7), white, front).position.z = 0.19
  const eyes = [[728, 760], [972, 727]].map(([x, y]) => {
    const eye = new Group(); eye.position.set(px(x), py(y), 0.35); eye.rotation.z = 0.08; front.add(eye)
    const ball = mesh(new SphereGeometry(1, 40, 28), ink, eye, false); ball.scale.set(0.182, 0.268, 0.045)
    const glint = mesh(new SphereGeometry(1, 28, 20), new MeshBasicMaterial({ color: WHITE }), eye, false); glint.scale.set(0.068, 0.082, 0.03); glint.position.z = 0.028
    return { eye, glint, x: px(x), y: py(y) }
  })

  // ---- the bin
  const bin = new Group(); scene.add(bin)
  const wall = [[0, 0.02], [0.5, 0.02], [0.56, 0.08], [0.7, 1.12]].map(([x, y]) => new Vector2(x, y))
  mesh(new LatheGeometry(wall, 48), new MeshStandardMaterial({ color: WHITE, roughness: 0.6, side: DoubleSide }), bin)
  for (const [r, y, w] of [[0.71, 1.13, 0.075], [0.545, 0.06, 0.06]]) { const ring = mesh(new TorusGeometry(r, w, 18, 64), ink, bin); ring.rotation.x = Math.PI / 2; ring.position.y = y }
  for (let i = 0; i < 14; i++) { const a = (i / 14) * Math.PI * 2, bar = mesh(new CylinderGeometry(0.02, 0.02, 0.72, 8), ink, bin, false); bar.position.set(Math.sin(a) * 0.645, 0.58, Math.cos(a) * 0.645); bar.rotation.set(0.13 * Math.cos(a), 0, -0.13 * Math.sin(a)) }

  // ---- the files: a coloured slab, an ink outline round it, and its picture on both sides
  const w = 0.66, h = 0.84, card = (grow) => rounded([[-w / 2 - grow, h / 2 + grow, 0.12 + grow], [w / 2 + grow, h / 2 + grow, 0.12 + grow], [w / 2 + grow, -h / 2 - grow, 0.12 + grow], [-w / 2 - grow, -h / 2 - grow, 0.12 + grow]], false)
  const cards = []
  STACKS.forEach((stack, tower) => stack.forEach((kind, level) => {
    const i = cards.length, a = (i * 2.39996) % (Math.PI * 2)
    cards.push({
      i, kind, tower, level, delay: rnd(), bob: rnd() * 6.28, spin: rnd() - 0.5,
      drift: { a, r: 1.9 + rnd() * 2.3, y: 0.35 + rnd() * 3.3, z: -2.6 + rnd() * 2.4, rx: (rnd() - 0.5) * 0.9, ry: (rnd() - 0.5) * 1.1, rz: (rnd() - 0.5) * 1.1 },
      leaves: (tower === 1 && level >= 5) || (tower === 0 && level >= 9),
    })
  }))
  const N = cards.length, one = new Color()
  const slabs = new InstancedMesh(solid(card(0), 0.1, 0.02, 2).translate(0, 0, -0.05), new MeshStandardMaterial({ roughness: 0.7 }), N)
  const edges = new InstancedMesh(solid(card(0.036), 0.15, 0.03, 2).translate(0, 0, -0.075), new MeshBasicMaterial({ color: INK, side: BackSide }), N)
  slabs.castShadow = slabs.receiveShadow = true
  const plate = new ShapeGeometry(card(-0.012), 10), uv = plate.attributes.uv, at = plate.attributes.position
  for (let i = 0; i < uv.count; i++) uv.setXY(i, at.getX(i) / w + 0.5, at.getY(i) / h + 0.5)
  plate.translate(0, 0, 0.0515)
  const faces = {}
  for (const kind of new Set(cards.map((c) => c.kind))) {
    const mine = cards.filter((c) => c.kind === kind); mine.forEach((c, k) => { c.k = k })
    faces[kind] = new InstancedMesh(plate, new MeshStandardMaterial({ map: face(kind), roughness: 0.75 }), mine.length)
    faces[kind].receiveShadow = true
  }
  const all = [slabs, edges, ...Object.values(faces)]
  all.forEach((m) => { m.frustumCulled = false; scene.add(m) })

  // ---- where everything is at each step
  let tall = false
  const flat = -Math.PI / 2, bigX = [0.02, 0.95, 1.88]
  const FOLDER = () => tall
    ? [[0, 0.35, 0, 1], [-0.42, 0.05, 0, 0.82], [-0.98, 0, 0.9, 0.47], [-0.98, 0, 0.9, 0.47], [0, 0.1, 0, 1.12]]
    : [[0.1, 0.3, 0, 1.12], [-0.55, 0.05, 0, 1], [-1.3, 0, 0.7, 0.72], [-1.3, 0, 0.7, 0.72], [0.1, 0.05, 0, 1.3]]
  const BIN = () => tall ? [0.3, 0, 1.9, 0.52] : [0.42, 0, 2.2, 0.66]
  const pose = (c, step, now) => {
    const d = c.drift, k = tall ? 0.52 : 0.62
    if (step === 0) {
      const t = now * 0.00006, a = d.a + t
      return { x: Math.cos(a) * d.r * k + (tall ? 0 : 0.3), y: d.y * (tall ? 1.15 : 1.05) + Math.sin(now * 0.0009 + c.bob) * 0.09, z: d.z - 0.3, rx: d.rx, ry: d.ry + Math.sin(now * 0.0005 + c.bob) * 0.18, rz: d.rz, s: tall ? 0.72 : 0.84, dim: 0 }
    }
    if (step === 1) {
      if (c.i === FOUND) return { x: tall ? 0.86 : 1.22, y: (tall ? 1.75 : 1.5) + Math.sin(now * 0.0014) * 0.03, z: 1.35, rx: 0, ry: -0.22, rz: -0.07, s: tall ? 0.95 : 1.4, dim: 0 }
      const cols = tall ? 5 : 7, col = c.i % cols, row = Math.floor(c.i / cols), x = (col - (cols - 1) / 2) * (tall ? 0.72 : 0.72)
      return { x: x + (tall ? 0 : 0.18), y: 0.45 + row * (tall ? 0.72 : 0.88), z: -2.1 + x * x * 0.045, rx: 0, ry: -x * 0.07, rz: 0, s: tall ? 0.7 : 0.74, dim: 1 }
    }
    if (step === 2 || (step === 3 && !c.leaves)) {
      const x = tall ? [-0.12, 0.56, 1.24][c.tower] : bigX[c.tower], s = tall ? 0.8 : 1.04
      return { x, y: 0.09 + c.level * 0.152 * s, z: tall ? -0.6 : -0.3, rx: flat, ry: 0, rz: c.spin * 0.34, s, dim: 0 }
    }
    if (step === 3) { const [x, , z, s] = BIN(); return { x: x + c.spin * 0.3, y: 0.3 + (c.i % 7) * 0.09, z: z + 0.1 * c.spin, rx: flat + c.spin, ry: c.spin * 2, rz: c.spin * 6, s: 0.6 * s, dim: 0 } }
    const f = FOLDER()[4]
    return { x: f[0] + c.spin * 0.6, y: 0.75, z: -0.12, rx: c.spin * 0.3, ry: 0, rz: c.spin, s: 0.4, dim: 0 }
  }

  const m4 = new Matrix4(), q = new Quaternion(), e = new Euler(), v = new Vector3(), sc = new Vector3()
  const lit = new Color('#ffffff'), dark = new Color('#e58a9b')
  let born = 0 // when the first moving frame was drawn: the folder pops up and the files fly out of it
  let x = 0, want = 0, last = 0, look = [-0.6, 0.1], mouse = null, blink = 2600, W = 0, H = 0

  function draw(now) {
    const width = canvas.clientWidth, height = canvas.clientHeight
    if (width !== W || height !== H) {
      W = width; H = height; tall = W / H < 0.95
      renderer.setPixelRatio(Math.min(devicePixelRatio, tall ? 1.75 : 2)); renderer.setSize(W, H, false)
      camera.aspect = W / H
    }
    const dt = Math.min(60, now - last || 16); last = now
    x = still ? want : mix(x, want, 1 - Math.exp(-dt * 0.0085))
    // It rests on each step and moves between them.
    const from = Math.min(3, Math.floor(x)), t = clamp((x - from - 0.2) / 0.6), F = FOLDER()

    const age = still ? 1 : born ? clamp((now - born) / 1150) : 0, up1 = clamp(age / 0.42) - 1, pop = Math.max(0.001, 1 + 2.4 * up1 ** 3 + 1.4 * up1 ** 2)

    // The folder.
    const a = F[from], b = F[from + 1], ft = smooth(t), breathe = Math.sin(now * 0.0021) * 0.012
    const fed = from === 3 ? smooth((t - 0.12) / 0.2) * (1 - smooth((t - 0.86) / 0.12)) : 0
    const gulp = from === 3 ? Math.sin(clamp((t - 0.86) / 0.14) * Math.PI * 2) * 0.1 * (1 - clamp((t - 0.86) / 0.14)) : 0
    folder.position.set(mix(a[0], b[0], ft), mix(a[1], b[1], ft) + (from === 0 ? (1 - ft) * Math.sin(now * 0.0013) * 0.05 : 0) + Math.sin(ft * Math.PI) * 0.22, mix(a[2], b[2], ft))
    const size = mix(a[3], b[3], ft) * pop
    folder.scale.set(size * (1 - breathe * 0.5 + gulp), size * (1 + breathe - gulp), size)
    front.rotation.x = fed * 0.62

    // What it looks at.
    const aim = (step) => step === 1 ? [0.85, 0.12] : step === 2 ? [0.95, 0.3] : step === 3 ? [0.75, -0.5] : null
    const rest = [-0.75, 0.05 + Math.sin(now * 0.0004) * 0.25], free = mouse ?? rest
    const g0 = aim(from) ?? free, g1 = aim(from + 1) ?? free
    let gx = mix(g0[0], g1[0], ft), gy = mix(g0[1], g1[1], ft)
    if (fed > 0.1) { gx = mix(gx, 0, fed); gy = mix(gy, 1, fed) }
    const ease = still ? 1 : 1 - Math.exp(-dt * 0.008)
    look = [mix(look[0], gx, ease), mix(look[1], gy, ease)]
    folder.rotation.set(-look[1] * 0.1, look[0] * 0.3, Math.sin(now * 0.0011) * 0.012)
    if (now > blink + 170) blink = now + 2200 + Math.random() * 3600
    const shut = still ? 0 : now > blink ? Math.sin(((now - blink) / 170) * Math.PI) : 0
    for (const { eye, glint, x: ex, y: ey } of eyes) {
      eye.position.x = ex + look[0] * 0.1; eye.position.y = ey + look[1] * 0.09
      eye.scale.y = 1 - shut * 0.9
      const l = Math.hypot(...look) || 1, n = Math.min(1, l * 1.4)
      glint.position.x = (look[0] / l) * 0.108 * n; glint.position.y = (look[1] / l) * 0.165 * n
    }

    // The bin comes for its step and leaves after it.
    const [bx, by, bz, bs] = BIN(), here = from === 2 ? smooth(t / 0.35) : from === 3 ? 1 - smooth(t / 0.22) : 0
    bin.visible = here > 0.002; bin.position.set(bx, by, bz); bin.scale.setScalar(Math.max(0.001, here * bs))

    // The files.
    for (const c of cards) {
      const spread = c.leaves && from >= 2 ? 0.5 : 0.42, begin = from === 2 ? 0.3 : 0
      const order = from === 1 ? 1 - (c.level / 17) : from === 2 ? 1 - c.level / 11 : c.delay
      const lag = from === 1 ? c.level / 17 : order
      let u = clamp((t - begin - lag * spread * (1 - begin)) / ((1 - begin) * (1 - spread)))
      const A = pose(c, from, now), B = pose(c, from + 1, now)
      let k = smooth(u), px_ = mix(A.x, B.x, k), py_ = mix(A.y, B.y, k), pz = mix(A.z, B.z, k), s = mix(A.s, B.s, k)
      if (from === 2 && c.leaves) { py_ += Math.sin(k * Math.PI) * 1.25 }
      else if (from === 1) py_ += Math.sin(k * Math.PI) * 0.5
      else if (from === 3) {
        // Up over the mouth of the folder first, then in.
        u = clamp((t - 0.16 - c.delay * 0.4) / 0.32)
        const up = smooth(u / 0.62), down = smooth((u - 0.62) / 0.38), top = 2.95 * F[4][3] / 1.3
        px_ = mix(A.x, B.x, up); pz = mix(A.z, B.z, up); py_ = mix(mix(A.y, top, up), B.y, down); s = mix(mix(A.s, 0.66, up), 0.4, down); k = up
        if (c.leaves) s *= 1 - smooth(t / 0.2)
        if (down >= 1) s = 0
      }
      if (age < 1) { const o = smooth((age - 0.16 - c.delay * 0.3) / 0.54); px_ = mix(0.1, px_, o); py_ = mix(1.3, py_, o) + Math.sin(o * Math.PI) * 0.5; pz = mix(-0.4, pz, o); s *= o }
      q.setFromEuler(e.set(A.rx, A.ry, A.rz)); const q2 = pose.q ??= new Quaternion(); q2.setFromEuler(e.set(B.rx, B.ry, B.rz)); q.slerp(q2, k)
      m4.compose(v.set(px_, py_, pz), q, sc.setScalar(Math.max(0.0001, s)))
      slabs.setMatrixAt(c.i, m4); edges.setMatrixAt(c.i, m4); faces[c.kind].setMatrixAt(c.k, m4)
      const dim = mix(A.dim, B.dim, k)
      faces[c.kind].setColorAt(c.k, one.copy(lit).lerp(dark, dim)); slabs.setColorAt(c.i, one.set(BODY[c.kind] ?? WHITE).lerp(dark, dim * 0.6))
    }
    all.forEach((m) => { m.instanceMatrix.needsUpdate = true; if (m.instanceColor) m.instanceColor.needsUpdate = true })

    // The camera: beside the words on a wide window, above them on a tall one.
    const high = from === 1 ? ft : from === 2 ? 1 : from === 3 ? 1 - ft : 0
    const short = tall && H < 740 // a small phone: less room above the words
    const far = tall ? (short ? 18.6 : 14.4) : Math.max(10.6, 17.4 / camera.aspect)
    const mx = mouse && !tall ? mouse[0] : 0, my = mouse && !tall ? mouse[1] : 0
    camera.position.set(mx * 0.35, mix(1.95, 3.3, high) + my * 0.12, far); camera.lookAt(0, tall ? mix(1.45, 1.3, high) : mix(1.7, 1.45, high), 0)
    camera.setViewOffset(W, H, tall ? 0 : -W * 0.215, tall ? H * (short ? 0.235 : 0.2) : 0, W, H)
    camera.updateProjectionMatrix()
    renderer.render(scene, camera)
  }

  let frame = 0
  const loop = (now) => { born ||= now; draw(now); frame = requestAnimationFrame(loop) }
  if (!still && matchMedia('(hover: hover)').matches) addEventListener('pointermove', (ev) => {
    const r = canvas.getBoundingClientRect() // from the folder's own place on the screen
    mouse = [clamp((ev.clientX - r.left - r.width * 0.7) / (r.width * 0.42), -1, 1), clamp((r.top + r.height * 0.5 - ev.clientY) / (r.height * 0.45), -1, 1)]
  }, { passive: true })
  return {
    draw,
    to(n) { want = clamp(n, 0, 4) },
    run(on) { if (on && !frame) { last = 0; frame = requestAnimationFrame(loop) } else if (!on && frame) { cancelAnimationFrame(frame); frame = 0 } },
  }
}
