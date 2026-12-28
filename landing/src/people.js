// /count: the app says once a day that one more person used it. Only sums are kept, per day, country
// and version. The address it came from is looked at to slow down a flood, and is not stored.
const no = (status) => new Response(null, { status, headers: { 'cache-control': 'no-store' } })

export function read(body) {
  const { version, macos, new: first, week, month } = body ?? {}
  if (typeof version !== 'string' || !/^\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(version)) return
  if (typeof macos !== 'string' || !/^\d{2}$/.test(macos)) return
  if (![first, week, month].every((b) => typeof b === 'boolean')) return
  return { version, macos, first, week, month }
}

export async function people(req, env) {
  if (req.method !== 'POST') return no(405)
  // Browsers and passing robots do not call themselves this.
  if (req.headers.get('user-agent') !== 'FiloFinder') return no(403)
  if (!(Number(req.headers.get('content-length')) <= 300)) return no(413)
  const { success } = await env.LIMIT.limit({ key: req.headers.get('cf-connecting-ip') ?? '' })
  if (!success) return no(429)
  const n = read(await req.json().catch(() => null))
  if (!n) return no(400)
  const day = new Date().toISOString().slice(0, 10), country = /^[A-Z][A-Z0-9]$/.test(req.cf?.country ?? '') ? req.cf.country : '??'
  try {
    await env.PEOPLE.prepare(`INSERT INTO days (day, country, version, macos, people, first, week, month) VALUES (?1, ?2, ?3, ?4, 1, ?5, ?6, ?7)
      ON CONFLICT DO UPDATE SET people = people + 1, first = first + ?5, week = week + ?6, month = month + ?7`)
      .bind(day, country, n.version, n.macos, +n.first, +n.week, +n.month).run()
  } catch (e) { console.warn(String(e)); return no(503) } // not counted: the app tries again later
  return no(204)
}
