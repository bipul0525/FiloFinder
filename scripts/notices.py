#!/usr/bin/env python3
"""Writes app/Resources/License and credits.txt: the license of FiloFinder, and the notices of everything
built into it. Run it after adding, removing or updating a library: python3 scripts/notices.py"""
import collections, json, pathlib, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "app/Resources/License and credits.txt"

def cargo(*args):
    return subprocess.run(["cargo", *args], cwd=ROOT / "core", check=True, capture_output=True, text=True).stdout

used = set()
for arch in ("aarch64", "x86_64"):
    tree = cargo("tree", "--locked", "-p", "filofinder-ffi", "-e", "normal", "--target", f"{arch}-apple-darwin", "--prefix", "none", "-f", "{p}")
    used |= {tuple(line.split()[:2]) for line in tree.splitlines() if line}

parts, texts, missing = [], collections.OrderedDict(), []
for p in sorted(json.loads(cargo("metadata", "--locked", "--format-version", "1"))["packages"], key=lambda p: p["name"]):
    if p["source"] is None or (p["name"], "v" + p["version"]) not in used:
        continue
    parts.append(f"{p['name']} {p['version']}: {p['license']}, {p['repository'] or 'https://crates.io/crates/' + p['name']}")
    folder = pathlib.Path(p["manifest_path"]).parent
    files = [f for f in sorted(folder.iterdir()) if f.is_file() and f.name.upper().startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE", "UNLICENSE", "COPYRIGHT"))]
    if not files:
        missing.append(p["name"])
    for f in files:
        text = f.read_text(errors="replace").strip()
        texts.setdefault(" ".join(text.split()), (text, []))[1].append(p["name"])

sparkle = next(iter(sorted(ROOT.glob("app/.build/*/checkouts/Sparkle/LICENSE"))), None)
if sparkle is None:
    sys.exit("Sparkle is not there yet: run scripts/build.sh once")

line = "=" * 78
out = [(ROOT / "LICENSE").read_text().strip(), line, "THE FIRST LICENSE, for FiloFinder up to 0.6.0 and the parts by riyaaa-04", (ROOT / "LICENSE-MIT").read_text().strip(), line,
       "LIBRARIES BUILT INTO FILOFINDER",
       "FiloFinder is built with the work of many people. Thank you. Each library keeps its own license;\n"
       "the source of each, unchanged, is at the address beside it. Where a library offers several licenses,\n"
       "FiloFinder uses it under the most permissive one (MIT where there is one). The text of\n"
       "MPL-2.0, which UniFFI is under, is at https://www.mozilla.org/MPL/2.0/",
       "Sparkle: MIT and others, https://github.com/sparkle-project/Sparkle\n"
       "Rust standard library: MIT or Apache-2.0, https://github.com/rust-lang/rust\n" + "\n".join(parts), line,
       "Sparkle\n\n" + sparkle.read_text().strip()]
for text, names in texts.values():
    out += [line, ", ".join(dict.fromkeys(names)) + "\n\n" + text]
OUT.write_text("\n\n".join(out) + "\n")
print(f"{len(parts)} libraries, {len(texts)} different texts, {OUT.stat().st_size // 1024} KB; no license file of their own: {', '.join(missing) or 'none'}")
