#!/usr/bin/env python3
# Deterministic benchmark documents for Downwrite perf pass. okooo5km(十里)
import random, os, sys, re
FIX = sys.argv[1] if len(sys.argv) > 1 else "Tests/Fixtures/diagrams"
OUT = os.path.dirname(os.path.abspath(__file__))
rnd = random.Random(42)
def mmd(n): return open(f"{FIX}/{n}.mmd").read().rstrip("\n")
DIAG = [("flowchart-readme"), ("sequence-blocks"), ("class-readme"), ("state-readme"), ("pie-basic"), ("gantt-basic")]
W = "the quiet river carried small boats past old stone houses while evening light settled over fields and distant hills slowly".split()
EMO = [":tada:", ":rocket:", ":smile:", ":warning:", ":sparkles:"]
def sent(n=14):
    return " ".join(rnd.choice(W) for _ in range(n))
def para(i, fn):
    s = f"{sent(10).capitalize()} **bold {rnd.choice(W)}** and *emphasis {rnd.choice(W)}*, see [link {i}](https://example.com/{i}) and `code_{i}()`. "
    s += f"The value $x^2 + y_{i}$ grows {EMO[i%5]} {sent(12)}. "
    if i % 3 == 0:
        fn.append(i); s += f"A noted claim[^n{i}]. "
    s += sent(20) + "."
    return s
def table(i):
    cols = 4 + i % 3; rows = 5 + i % 6
    h = "| " + " | ".join(f"Col{c}" for c in range(cols)) + " |"
    d = "| " + " | ".join(["---", ":---:", "---:"][c % 3] for c in range(cols)) + " |"
    body = ["| " + " | ".join(f"r{r}c{c} {rnd.choice(W)}" for c in range(cols)) + " |" for r in range(rows)]
    return "\n".join([h, d] + body)
CODE = {
 "swift": "struct Point {\n    var x: Double\n    var y: Double\n    func dist(to o: Point) -> Double {\n        let dx = x - o.x, dy = y - o.y\n        return (dx * dx + dy * dy).squareRoot()\n    }\n}\nfunc total(_ ps: [Point]) -> Double {\n    var t = 0.0\n    for (a, b) in zip(ps, ps.dropFirst()) { t += a.dist(to: b) }\n    return t // sum\n}\nlet pts = (0..<10).map { Point(x: Double($0), y: Double($0 * $0)) }\nprint(total(pts))",
 "python": "import json\nfrom dataclasses import dataclass\n\n@dataclass\nclass Item:\n    name: str\n    qty: int = 1\n\ndef load(path):\n    with open(path) as f:\n        return [Item(**d) for d in json.load(f)]\n\nfor it in load('items.json'):\n    if it.qty > 3:  # bulk\n        print(f\"{it.name}: {it.qty}\")\n    else:\n        pass",
 "js": "const items = [1, 2, 3, 4, 5];\nfunction sum(xs) {\n  return xs.reduce((a, b) => a + b, 0);\n}\nclass Counter {\n  constructor() { this.n = 0; }\n  inc() { this.n += 1; return this; }\n}\n// run\nconst c = new Counter().inc().inc();\nconsole.log(sum(items), c.n, `done ${c.n}`);\nexport default sum;",
 "json": '{\n  "name": "bench",\n  "version": "1.0.0",\n  "tags": ["a", "b", "c"],\n  "nested": {\n    "enabled": true,\n    "count": 42,\n    "ratio": 0.75,\n    "none": null\n  },\n  "list": [\n    {"id": 1, "ok": true},\n    {"id": 2, "ok": false}\n  ]\n}',
 "bash": "#!/bin/bash\nset -euo pipefail\nfor f in *.md; do\n  if [ -s \"$f\" ]; then\n    echo \"processing $f\"\n    wc -l \"$f\" | awk '{print $1}'\n  fi\ndone\n# done\nexport PATH=\"$HOME/bin:$PATH\"\nmake -j4 && make install",
}
MATH = [r"\int_0^\infty e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}", r"\sum_{k=1}^{n} k = \frac{n(n+1)}{2}", r"\mathbf{A}\mathbf{x} = \lambda \mathbf{x}", r"e^{i\pi} + 1 = 0", r"\nabla \cdot \mathbf{E} = \frac{\rho}{\varepsilon_0}"]
def csv(i):
    n = 10 + (i * 4) % 20
    return "id,name,score,note\n" + "\n".join(f'{r},user{r},{(r*37)%100},"note, {rnd.choice(W)}"' for r in range(1, n))
def build(target):
    fn = []; out = ["# Downwrite Benchmark Document", "", "[TOC]", ""]
    sec = 0; tb = cd = mt = dg = cs = co = 0
    lines = lambda: sum(len(x.split("\n")) for x in out)
    langs = list(CODE)
    while sec < 20:
        sec += 1
        out += [f"## Chapter {sec}: {sent(3).title()}", ""]
        for sub in range(1, 3):
            out += [f"### Section {sec}.{sub}", ""]
            for p in range(3): out += [para(sec*10+sub*2+p, fn), ""]
            if tb < 25 and (sec + sub) % 1 == 0 and (sec*2+sub) % 2 == 0 or tb < sec*1.2: out += [table(tb), ""]; tb += 1
            if cd < 30 and cd < sec*2: l = langs[cd % 5]; out += [f"```{l}", CODE[l], "```", ""]; cd += 1
            if mt < 15 and sub == 1 and mt < sec*0.75: out += ["$$", MATH[mt % 5], "$$", ""]; mt += 1
            if sec % 3 == 1 and sub == 2 and dg < 6: out += ["```mermaid", mmd(DIAG[dg]), "```", ""]; dg += 1
            if cs < 6 and sec % 3 == 2 and sub == 1: out += ["```csv", csv(cs), "```", ""]; cs += 1
            if sec % 4 == 0 and sub == 1:
                out += ["> [!NOTE]", f"> {sent(10)}", "", "> [!WARNING] Careful here", f"> {sent(8)}", ""]; co += 1
            if sub == 1: out += ["- [ ] task one", "- [x] task done", "- [ ] task three", "  - nested item a", "    - deeper item", "  - nested item b", "", "1. first", "2. second", "   - mixed child", "3. third", ""]
            if sec in (5, 15) and sub == 2: out += ["Term One", ": Definition of the first term", ": Another definition", "", "Term Two", ": Second definition", ""]
            if lines() >= target and sec >= 20: break
    out += ["## Notes", ""]
    for i in fn: out += [f"[^n{i}]: Footnote text for item {i}: {sent(8)}.", ""]
    return "\n".join(out).rstrip("\n") + "\n"
# keep main doc <= ~2000 lines by padding paragraphs
doc = build(2000)
n = len(doc.split("\n"))
open(f"{OUT}/bench.md", "w").write(doc)
# diagrams doc
d = ["# Many diagrams", ""]
names = ["flowchart-readme","sequence-blocks","pie-basic","gantt-basic","state-readme","flowchart-lr"]
for i in range(20):
    d += [f"## Diagram {i}", "", f"Inline $a_{i}+b$ and $c^{i}$ here.", "", "```mermaid", mmd(names[i % len(names)]) + f"\n%% variant {i}", "```", "", f"Inline $\\alpha_{i}$ and $\\beta^2$.", "", "$$", MATH[i % 5], "$$", ""]
open(f"{OUT}/bench-diagrams.md", "w").write("\n".join(d) + "\n")
plain = "\n\n".join(" ".join(rnd.choice(W) for _ in range(40)) for _ in range(25)) + "\n"
open(f"{OUT}/plain50.md", "w").write(plain)

# --- variants for the frame-time study ---
open(f"{OUT}/empty.md", "w").write("")
rnd2 = random.Random(7)
def prose(n): return " ".join(rnd2.choice(W) for _ in range(n))
pl = []
for c in range(1, 41):
    pl += [f"## Chapter {c}", ""]
    for sct in range(1, 4):
        pl += [f"### Section {c}.{sct}", ""]
        for _ in range(7): pl += [prose(40).capitalize() + ".", ""]
open(f"{OUT}/plain.md", "w").write("\n".join(["# Plain prose", ""] + pl) + "\n")
# split of the mixed doc: keep prose/headings plus only selected block kinds
def split(keep):
    out = []; ls = doc.split("\n"); i = 0
    while i < len(ls):
        l = ls[i]
        kind = None; j = i
        if l.startswith("```"):
            lang = l[3:]; j = i + 1
            while j < len(ls) and not ls[j].startswith("```"): j += 1
            kind = "mermaid" if lang == "mermaid" else "csv" if lang == "csv" else "code"
        elif l == "$$":
            j = i + 1
            while j < len(ls) and ls[j] != "$$": j += 1
            kind = "math"
        elif l.startswith("|"):
            while j + 1 < len(ls) and ls[j + 1].startswith("|"): j += 1
            kind = "table"
        elif l == "[TOC]": kind = "toc"
        elif l.startswith("> [!") or l.startswith("- [") or l.startswith("  - ") or l.startswith("    - ") or re.match(r"^\d\. ", l) or l.startswith(": ") or l.startswith("[^"): kind = "other"
        if kind is None or kind in keep: out += ls[i:j+1]
        i = j + 1
    return "\n".join(out)
open(f"{OUT}/bench-tables.md", "w").write(split({"table"}))
open(f"{OUT}/bench-cards.md", "w").write(split({"math", "mermaid", "csv", "toc"}))
