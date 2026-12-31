// node render.mjs stills <folder> <t> <t> …   pictures of single moments
// node render.mjs film <out.mp4> [fps]        the whole picture, without sound, drawn by several browsers side by side
import http from 'node:http'; import fs from 'node:fs'; import os from 'node:os'; import path from 'node:path'; import { spawn, execFileSync } from 'node:child_process'; import { once } from 'node:events'
const here = import.meta.dirname, root = path.dirname(here), [mode, target, ...rest] = process.argv.slice(2)
execFileSync(root + '/node_modules/.bin/esbuild', [here + '/film.js', '--bundle', '--format=esm', `--outfile=${here}/build/film.js`, '--log-level=warning'], { cwd: root, stdio: 'inherit' })
const types = { html: 'text/html', js: 'text/javascript', woff2: 'font/woff2', png: 'image/png', jpg: 'image/jpeg' }
const srv = http.createServer((q, r) => fs.readFile(path.join(root, decodeURIComponent(q.url.split('?')[0])), (e, d) => { r.writeHead(e ? 404 : 200, { 'content-type': types[q.url.split('.').pop()] ?? 'text/plain' }); r.end(d) })).listen(0, '127.0.0.1'); await once(srv, 'listening')
async function browser() {
  const dir = fs.mkdtempSync(os.tmpdir() + '/film-'), chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', '--remote-debugging-port=0', `--user-data-dir=${dir}`, '--no-first-run', '--hide-scrollbars', '--force-device-scale-factor=1', '--window-size=1920,2200', 'about:blank'], { stdio: 'ignore' })
  let port; for (let i = 0; i < 100 && !port; i++) { await new Promise((r) => setTimeout(r, 100)); try { port = fs.readFileSync(dir + '/DevToolsActivePort', 'utf8').split('\n')[0] } catch {} }
  const tab = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find((x) => x.type === 'page'), ws = new WebSocket(tab.webSocketDebuggerUrl); await once(ws, 'open')
  let id = 0; const wait = {}; ws.onmessage = (m) => { const d = JSON.parse(m.data); if (d.id) wait[d.id](d); if (d.method === 'Runtime.exceptionThrown') console.error(d.params.exceptionDetails.exception?.description ?? d.params.exceptionDetails.text) }
  const send = (method, params = {}) => new Promise((r) => { wait[++id] = r; ws.send(JSON.stringify({ id, method, params })) })
  const js = async (e) => { const r = await send('Runtime.evaluate', { expression: e, awaitPromise: true, returnByValue: true }); if (r.result.exceptionDetails) throw new Error(r.result.exceptionDetails.exception?.description); return r.result.result.value }
  await send('Runtime.enable'); await send('Page.navigate', { url: `http://127.0.0.1:${srv.address().port}/video/film.html` }); let ok; for (let i = 0; i < 200 && !ok; i++) { await new Promise((r) => setTimeout(r, 100)); ok = await js('window.ok').catch(() => 0) } if (!ok) throw new Error('the page did not get ready')
  return { js, async close() { ws.close(); chrome.kill(); await once(chrome, 'exit'); fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }) } }
}
try {
  if (mode === 'stills') {
    fs.mkdirSync(target, { recursive: true }); const b = await browser()
    for (const t of rest) fs.writeFileSync(`${target}/${(+t).toFixed(2).padStart(5, '0')}.jpg`, Buffer.from(await b.js(`shot(${+t}, .9)`), 'base64')); await b.close()
  } else {
    const fps = +(rest[0] ?? 60), tmp = fs.mkdtempSync(os.tmpdir() + '/film-parts-'), { END } = await import('./timeline.js'), all = Math.round(END * fps), parts = 6, starts = Array.from({ length: parts }, (_, i) => Math.round(all * i / parts)), ends = [...starts.slice(1), all], began = Date.now()
    await Promise.all(starts.map(async (from, i) => {
      const b = await browser(), ff = spawn('ffmpeg', ['-v', 'error', '-y', '-f', 'image2pipe', '-framerate', fps, '-c:v', 'mjpeg', '-i', '-', '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '12', '-pix_fmt', 'yuv420p', `${tmp}/${i}.mp4`], { stdio: ['pipe', 'inherit', 'inherit'] })
      for (let n = from; n < ends[i]; n++) if (!ff.stdin.write(Buffer.from(await b.js(`shot(${n / fps})`), 'base64'))) await once(ff.stdin, 'drain')
      ff.stdin.end(); await once(ff, 'exit'); await b.close(); console.log(`part ${i + 1}: ${ends[i] - from} pictures, ${Math.round((Date.now() - began) / 1000)} s`)
    }))
    fs.writeFileSync(tmp + '/list.txt', starts.map((_, i) => `file '${tmp}/${i}.mp4'`).join('\n')); execFileSync('ffmpeg', ['-v', 'error', '-y', '-f', 'concat', '-safe', '0', '-i', tmp + '/list.txt', '-c', 'copy', target]); fs.rmSync(tmp, { recursive: true })
  }
} finally { srv.close() }
