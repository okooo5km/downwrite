# Welcome to Downwrite

A quiet place to write Markdown. The syntax **disappears** while you read and *comes back* when your cursor touches it — click into this sentence and watch the asterisks appear.

## Write the way you think

Everything you already know works: **bold**, *italic*, ~~strikethrough~~, ==highlights==, `inline code` and [links](https://commonmark.org/help/). Press ⌘K to turn selected text into a link, or paste a URL over a selection.

Plain HTML works too: <kbd>⌘K</kbd>, <mark>marked</mark>, <u>underlined</u>, x<sup>2</sup>, H<sub>2</sub>O and <a href="https://commonmark.org/">a link</a> are styled as you read, and their tags come back when your cursor touches them.

> Good writing is rewriting. The best editor is the one that gets out of your way.

### Lists that keep up

- Press Return to continue a list, twice to leave it
  - Tab indents, ⇧Tab outdents
- [x] Task lists are clickable
- [ ] Try ticking this one

1. Numbered lists renumber themselves
2. As you press Return

## Code and tables

```swift
func greet(_ name: String) -> String {
    "Hello, \(name)!"
}
```

Tables are editable grids: click a cell and type, press Tab to jump to the next cell (from the last one it adds a row), drag the grips to reorder rows and columns, and right-click for everything else.

| Shortcut | Action            |
| -------- | ----------------- |
| ⌘B       | **Bold**          |
| ⌘I       | *Italic*          |
| ⌘K       | Link              |
| ⌥⌘T      | Insert a table    |
| ⌃⌘O      | Table of contents |

## Diagrams

Fenced `mermaid` blocks render as live diagrams. Click one to edit its source.

```mermaid
flowchart LR
    Idea([Idea]) --> Draft[Write in Markdown]
    Draft --> Review{Happy?}
    Review -- yes --> Share([Share])
    Review -- no --> Draft
```

Whole blocks of HTML are drawn too, under their source:

<p align="center"><b>Centred</b>, <i>styled</i> and <u>laid out</u> by the web engine.</p>

---

Footnotes[^1] are understood too, and so is math: $e^{i\pi} + 1 = 0$ is typeset in the line, and a `$$` block on lines of its own is set centred. Open **Settings** (⌘,) to choose a theme (or add one from VS Code) and a font, and press ⌘/ to see the raw Markdown.

[^1]: Like this one.
