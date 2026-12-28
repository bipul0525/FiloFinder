// /get/mac: the newest release's disk image, straight away. Its name has the version in it, so the
// page can't link to it itself.
const REPO = 'https://github.com/bipul0525/FiloFinder/releases'
const to = (url) => new Response(null, { status: 302, headers: { location: url, 'cache-control': 'no-store', 'x-robots-tag': 'noindex' } })

export default {
  async fetch(req, env) {
    if (new URL(req.url).pathname !== '/get/mac') return env.ASSETS.fetch(req)
    try {
      const r = await fetch(`${REPO}/latest/download/appcast.xml`, { cf: { cacheTtl: 300, cacheEverything: true } })
      const version = (await r.text()).match(/<sparkle:shortVersionString>(\d+\.\d+\.\d+)</)?.[1]
      if (version) return to(`${REPO}/download/v${version}/Filofinder-${version}.dmg`)
    } catch {}
    return to(`${REPO}/latest`) // GitHub didn't answer: the list of files is better than an error
  },
}
