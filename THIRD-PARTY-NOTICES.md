# Third-party notices

Downwrite is licensed under the GNU General Public License v3.0 (see `LICENSE`). It includes the following third-party
software, each under a licence that is compatible with GPL-3.0. Their full licence texts are in `ThirdParty/` in the source
repository and in `Downwrite.app/Contents/Resources/Legal/` inside the app.

| Component | Used for | Licence | Copyright | Text |
| --- | --- | --- | --- | --- |
| [swift-markdown](https://github.com/swiftlang/swift-markdown) | Markdown parsing (Swift package, linked into the app) | Apache-2.0 | © 2021 Apple Inc. and the Swift project authors | `ThirdParty/swift-markdown-LICENSE.txt`, `ThirdParty/swift-markdown-NOTICE.txt` |
| [cmark-gfm](https://github.com/github/cmark-gfm) (via [swift-cmark](https://github.com/swiftlang/swift-cmark)) | CommonMark + GFM parser used by swift-markdown | BSD-2-Clause (with MIT components; see file) | © 2014 John MacFarlane, GitHub, Inc. and contributors | `ThirdParty/cmark-gfm-COPYING.txt` |
| [Catppuccin](https://github.com/catppuccin/palette) (palette, Latte and Mocha) | Colour values for the *Catppuccin Latte* and *Catppuccin Mocha* editor themes (hex values only; no code) | MIT | © 2021 Catppuccin | `ThirdParty/catppuccin-LICENSE.txt` |
| [Radix Colors](https://github.com/radix-ui/colors) (slate, indigo, yellow scales) | Colour values for the *Radix* editor themes (hex values only; no code) | MIT | © 2021–2022 Modulz | `ThirdParty/radix-colors-LICENSE.txt` |
| [gemoji](https://github.com/github/gemoji) v4.1.0 (`db/emoji.json`) | The `:shortcode:` emoji names and characters (data only, generated into `EmojiTable.swift` by `scripts/generate-emoji.py`; no code) | MIT | © 2019 GitHub, Inc. | `ThirdParty/gemoji-LICENSE.txt` |
| [beautiful-mermaid-swift](https://github.com/lukilabs/beautiful-mermaid-swift) 1.0.4 (commit `6a23a29e91af8f5b3e9fc09945332ca193bd69ec`) | Mermaid parsing, layout and SVG writing in Swift (vendored source in `Sources/DownwriteDiagrams/Vendor/BeautifulMermaid`); modified: ELK layout removed, see its `VENDORED.md` | MIT | © 2026 Craft Docs | `ThirdParty/beautiful-mermaid-swift-LICENSE.txt` |
| [dagre-swift](https://github.com/lukilabs/dagre-swift) 0.1.0 (commit `92efb78b73a8b665ee74bacfb0f1f5b17bbe1b38`) | Graph layout for the diagrams (vendored source in `Sources/DownwriteDiagrams/Vendor/Dagre`); modified, see its `VENDORED.md` | MIT | © 2026 Luki Labs | `ThirdParty/dagre-swift-LICENSE.txt` |
| [Inter](https://github.com/rsms/inter) 4.1 (release `v4.1`, `Inter-4.1.zip`) | The diagrams' typeface: a subset of Inter v4.1 (Regular, Medium, SemiBold, Bold; Latin, punctuation, arrows, currency and a few symbols; hinting removed), `Inter-*.woff2` in the app's resources and embedded in exported pages that contain a diagram. Inter declares no Reserved Font Name, so the subset keeps the name | SIL OFL 1.1 | © 2016 The Inter Project Authors | `ThirdParty/Inter-OFL.txt` |

## Compatibility note

Apache-2.0 code may be combined into a GPL-3.0 work (it is *not* compatible with GPL-2.0-only, which is one reason this
project is GPL-3.0). If a dependency is added or upgraded, update this file and `ThirdParty/`.
