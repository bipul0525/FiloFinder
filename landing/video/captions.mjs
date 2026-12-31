// The captions of the film, from the times of the voice's words: node captions.mjs → ../public/film/captions.vtt
import { writeFileSync } from 'node:fs'
import { WORDS } from './build/voice.js'
const t = (s) => new Date(s * 1000).toISOString().slice(11, 23)
const lines = []
let now = []
const close = () => { if (now.length) lines.push(now); now = [] }
WORDS.forEach((w, i) => {
  now.push(w)
  const next = WORDS[i + 1]
  // A new line after a sentence, unless it is very short and the next one follows at once.
  if (!next || (/[.?!:]$/.test(w[0]) && (now.length > 3 || next[1] - w[2] > .35))) close()
})
const said = (l) => l.map((w) => w[0]).join(' ').replace(/feelo finder,? dot,? bee-?pool,? dot,? site/i, 'filofinder.bipul.site').replaceAll('Feelo Finder', 'FiloFinder').replace('Command M', '⌘M')
writeFileSync('../public/film/captions.vtt', 'WEBVTT\n\n' + lines.map((l, i) => `${t(l[0][1])} --> ${t(Math.min(l.at(-1)[2] + .5, lines[i + 1]?.[0][1] ?? 99))}\n${said(l)}\n`).join('\n'))
