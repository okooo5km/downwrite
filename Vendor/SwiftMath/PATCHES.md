# Downwrite's changes to SwiftMath

`Sources/` is upstream's `Sources/SwiftMath/MathRender` at the commit in `UPSTREAM`, flattened one level, with the six
patches below and nothing else. Every changed line in the source carries a `DOWNWRITE PATCH Pn` comment or is listed here.
Upstream copyright headers are kept as they were. Check with:

```sh
git clone https://github.com/mgriebling/SwiftMath.git /tmp/sm && git -C /tmp/sm checkout dc079d84dfdc2f782a124c1506d025ed15967f4e
diff -ru /tmp/sm/Sources/SwiftMath/MathRender Vendor/SwiftMath/Sources
```

The output is exactly: the three files P4 removes, the one file P3 adds, and the hunks of P1 and P2 in `MTFont.swift`,
`MTFontManager.swift`, `MTMathListDisplay.swift` and `MTTypesetter.swift`, the one hunk of P5 in
`MTMathListBuilder.swift`, and the hunks of P6 in `MTFontManager.swift`, `MTTypesetter.swift`, `MTMathAtomFactory.swift`
and `MTMathListDisplay.swift`.

## P1 · Font lookup

Upstream finds its fonts in a SwiftPM resource bundle (`Bundle.module` + `mathFonts.bundle`) and force-unwraps every step.
Downwrite ships the one font file in its own resources, so:

- `MTFont.swift`: the `fontBundle` property is replaced by `public static var fontFile: (String, String) -> URL?`
  (`nonisolated(unsafe)`; name and extension in, file URL out; returns nil until the host sets it). `MathRenderer.configure()`
  sets it to `AppResources.url`.
- `MTFont.swift`: `init(fontWithName:size:)` becomes `init?(fontWithName:size:)` and reads the `.otf` and the `.plist`
  through `fontFile`; a missing or unreadable file returns nil instead of trapping.
- `MTFontManager.swift`: `font(withName:size:)` returns nil when the font cannot be loaded (and caches nothing), instead of
  force-unwrapping.

## P2 · Visibility

So the app can typeset off the main thread without a view, and draw or outline the result itself:

- `MTTypesetter.swift`: `class MTTypesetter` → `public class MTTypesetter`;
  `static func createLineForMathList(_:font:style:maxWidth:)` → `public static func …`.
- `MTMathListDisplay.swift`: `MTDisplay.textColor` and its nine overrides (in `MTCTLineDisplay`, `MTMathListDisplay`,
  `MTFractionDisplay`, `MTRadicalDisplay`, `MTLargeOpLimitsDisplay`, `MTLineDisplay`, `MTBoxDisplay`,
  `MTStretchedGlyphDisplay` and `MTAccentDisplay`) become `public`. These one-word hunks carry no comment.
- `MTMathListDisplay.swift`: `MTRadicalDisplay._radicalGlyph` and `_radicalShift` change from `private` to internal, for P3.

## P3 · Outline walker

New file `MTDisplay+Outline.swift`: the protocol `MTOutlineSink` (glyphs with their font, positions, transform and colour;
lines; frames; push and pop of a clip rectangle; and `unknown` for a display class it does not know) and
`MTDisplay.outline(into:transform:)`, which mirrors the `draw(_:)` of the eleven display classes the typesetter builds (every concrete `MTDisplay` subclass; `MTDisplayDS` is only their shared base) and reports what it
would draw, in the root display's coordinates (y up, baseline at y = 0). The export turns this into SVG path data.

## P4 · Trim

Removed, because Downwrite does not use them and they would pull in a second font API or UI code:

- `MTMathUILabel.swift`, `MTLabel.swift`, `MTMathImage.swift` (views and image rendering).
- Upstream's `Sources/SwiftMath/MathBundle/` (the v2 font API with its own `Bundle.module` lookup) and
  `Sources/SwiftMath/mathFonts.bundle/` (twelve fonts; only `latinmodern-math.otf` and `.plist` are kept, moved
  unmodified to `Sources/Downwrite/Resources/`, with the bundle's `LICENSE` and `GUST-FONT-LICENSE.txt` in `ThirdParty/`).
- Upstream's tests, documentation, images and `Package.swift` (the target is declared in Downwrite's `Package.swift`).
- `MTFontManager.swift`: the eleven accessors for fonts that are not vendored (`kpMathLightFont` … `leteSansFont`);
  `latinModernFont(withSize:)` and `defaultFont` stay.

## P5 · A `}` inside an optional argument

Found by Downwrite's fuzz (`MathRendererTests.testFuzzedAndAdversarialSourcesEndAsALayoutOrANote`, 2026-11-26): in
`MTMathListBuilder.buildInternal(_:stopChar:)`, a `}` met while another stop character is awaited (the `]` of `\sqrt[3+1}`)
reached `assert(stop == nil, "This should have been handled before")`, a trap in a debug build (`swift test`, `swift run`;
`-O` compiles the assertion out, so a release build went on past it). The assertion is replaced by the error the source has:
`setError(.characterNotFound, message: "Expected character not found: <stop>")` and `return nil`.
`MathRendererTests.testAClosingBraceInsideAnOptionalArgumentIsAnErrorNotATrap` guards it.

## P6 · Typesetting on several threads at once

Found 2026-11-27: the app crashed on opening a document with many formulas (`EXC_BAD_ACCESS` in `_swift_release_dealloc` under
`MTFontManager.font(withName:size:)`, from `MathCache.prewarm`'s `concurrentPerform`; `MathRenderer.exportOutcomes` typesets the
same way). Upstream says the typesetter is thread-safe, but its shared state was not:

- `MTFontManager.swift`: the font map was `@RWLocked var nameToFontMap`. Reading a property wrapped in a struct copies the
  wrapper, and with it the dictionary, before the wrapper's getter takes its lock, and `font(withName:size:)` was
  check-then-load-then-store, so threads starting from an empty map copied the dictionary while another replaced it and
  released fonts they did not own. Now a plain dictionary behind one `NSLock` held for the whole lookup (check, load, store
  and the copy to another size); `nameToFontMap` stays as a locked accessor (tests empty it). `RWLock.swift` is left as
  upstream has it, now unused.
- `MTTypesetter.swift`: `interElementSpaceArray`, filled on first use under a lock but checked and read outside it, is a
  global `let` (Swift initialises it once, thread-safely); `getInterElementSpaces()` returns it.
- `MTMathAtomFactory.swift`: `delimValueToName`, `accentValueToName` and `textToLatexSymbolName` had the same double-checked
  locking; each getter now holds its lock throughout (the inner lock taken only to store is gone; `add(latexSymbol:value:)`
  reads the table before it takes the lock, so nothing nests).
- `MTMathListDisplay.swift`: `isIos6Supported()` wrote two static flags on first use; it returns a global `let`.

Read-only shared state is left alone: the static `let` tables, `supportedLatexSymbols` (written only by
`add(latexSymbol:value:)`, which Downwrite never calls), `MTFont.fontFile` and `MTLayoutConventions.current` (both set once
in `MathRenderer.configure()` before anything is typeset). `MathConcurrencyTests` guards it: typesetting, `MathCache.prewarm`
with more than one thread and `exportOutcomes`, each over many rounds that start from an empty font map. Before the patch each
of its three tests crashed the test process (signal 11); Thread Sanitizer reported the map and `interElementSpaceArray`.

## Re-vendoring

Clone upstream at the new commit, copy `Sources/SwiftMath/MathRender` to `Sources/`, reapply P1 to P6 (search for
`DOWNWRITE PATCH`), update `UPSTREAM`, compare the font files with `cmp`, and run
`swift test --filter "MathRendererTests|LicenseTests"`. If an error message in `MTMathListBuilder.swift` changes, check
`MathFailure`'s detail parsing (`MathRendererTests.testSwiftMathErrorsBecomeDownwritesNotes`).
