// /numbers: how often FiloFinder was downloaded, version by version, and what else GitHub counts.
// Nothing is written down here by hand: when GitHub can't be asked, the last answer it gave is used
// for up to a week, and after that there is no number at all.
import { people } from './people.js'

const API = 'https://api.github.com/repos/bipul0525/FiloFinder'
const ask = async (path, token) => {
  const headers = { accept: 'application/vnd.github+json', 'user-agent': 'website' }
  if (token) headers.authorization = `Bearer ${token}`
  const r = await fetch(API + path, { headers })
  if (r.status === 401 && token) return ask(path) // it ran out: what everybody may see is still there
  if (!r.ok) throw new Error(`GitHub said ${r.status}`)
  return r.json()
}
// Clones and visits of the last 14 days, which GitHub only shows to the owner. That takes the secret
// GITHUB_TOKEN (this repository only, "Administration: read"). Without it they are left out.
const traffic = async (what, token) => {
  if (!token) return
  try {
    const { count, uniques } = await ask(`/traffic/${what}`, token)
    if (Number.isInteger(count) && Number.isInteger(uniques)) return { count, people: uniques }
  } catch (e) { console.warn(what, String(e)) }
}

export async function count({ GITHUB_TOKEN: token }) {
  const releases = async () => {
    const all = []
    for (let page = 1; ; page++) {
      const some = await ask(`/releases?per_page=100&page=${page}`, token)
      all.push(...some)
      if (some.length < 100) return all
    }
  }
  const [{ stargazers_count: stars }, all, clones, visits] = await Promise.all([ask('', token), releases(), traffic('clones', token), traffic('views', token)])
  if (!Number.isInteger(stars)) throw new Error('no star count')
  // The app itself, as a disk image or a ZIP; not the checksums or the file that announces updates.
  const versions = all.filter((r) => !r.draft).map((r) => {
    const of = (end) => r.assets.filter((a) => a.name.endsWith(end)).reduce((sum, a) => sum + a.download_count, 0)
    return { version: r.tag_name.replace(/^v/, ''), on: r.published_at, dmg: of('.dmg'), zip: of('.zip') }
  }).sort((a, b) => b.on.localeCompare(a.on))
  return { stars, downloads: versions.reduce((sum, v) => sum + v.dmg + v.zip, 0), versions, clones, visits, at: Date.now() }
}

const MINUTE = 60e3
async function numbers(req, env, ctx) {
  const key = new Request(new URL('/numbers', req.url)), kept = await caches.default.match(key)
  let n = kept && await kept.json()
  // Without a token GitHub answers 60 questions an hour, for everybody on the same Cloudflare address.
  if (!n || Date.now() - n.at > (env.GITHUB_TOKEN ? 10 : 60) * MINUTE) {
    try {
      n = await count(env)
      ctx.waitUntil(caches.default.put(key, Response.json(n, { headers: { 'cache-control': 'public, max-age=604800' } })))
    } catch (e) { console.warn(String(e)) }
  }
  const headers = { 'x-robots-tag': 'noindex', 'cache-control': n ? 'public, max-age=300' : 'no-store' }
  return n ? Response.json(n, { headers }) : new Response(null, { status: 503, headers })
}

// /get/mac: the newest release's disk image, straight away. Its name has the version in it, so the
// page can't link to it itself.
const REPO = 'https://github.com/bipul0525/FiloFinder/releases'
const to = (url) => new Response(null, { status: 302, headers: { location: url, 'cache-control': 'no-store', 'x-robots-tag': 'noindex' } })

export default {
  async fetch(req, env, ctx) {
    const { pathname } = new URL(req.url)
    if (pathname === '/numbers') return numbers(req, env, ctx)
    if (pathname === '/count') return people(req, env)
    if (pathname !== '/get/mac') return env.ASSETS.fetch(req)
    try {
      const r = await fetch(`${REPO}/latest/download/appcast.xml`, { cf: { cacheTtl: 300, cacheEverything: true } })
      const version = (await r.text()).match(/<sparkle:shortVersionString>(\d+\.\d+\.\d+)</)?.[1]
      if (version) return to(`${REPO}/download/v${version}/Filofinder-${version}.dmg`)
    } catch {}
    return to(`${REPO}/latest`) // GitHub didn't answer: the list of files is better than an error
  },
}
