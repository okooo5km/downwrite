import AppKit
import WebKit
import UniformTypeIdentifiers
import DownwriteCore
import DownwriteDiagrams

// MARK: - Card view

/// A card showing one rendered preview: a Mermaid diagram (drawn natively by a `DiagramCanvas`), an image, or a block of
/// the document's own HTML (WebKit, locked down: see `HTMLSupport`). It never takes mouse events, so clicks and scrolling
/// fall through to the text view underneath.
final class DiagramView: NSView, WKNavigationDelegate {
    enum Mode { case diagram, image, html }

    /// Created only when HTML is shown: a diagram, image or label card has no web view (spec R14).
    private var web: WKWebView?
    private let canvas = DiagramCanvas()
    private let imageView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private(set) var naturalSize: MermaidSupport.Size?
    private(set) var mode = Mode.diagram
    var isImage: Bool { mode == .image }
    var isHTML: Bool { mode == .html }
    /// Whether this card has a web view at all (tests).
    var hasWebView: Bool { web != nil }
    /// The picture the card draws, if it shows one (tests).
    var drawing: DiagramDrawing? { canvas.isHidden ? nil : canvas.drawing }
    var diagramCanvas: DiagramCanvas { canvas }

    /// How the label reads: an error, the calm unsupported-type note (spec R18) or "Rendering…".
    enum LabelStyle { case error, note, loading }
    private(set) var labelStyle = LabelStyle.error
    var labelText: String? { label.isHidden ? nil : label.stringValue }
    var labelColor: NSColor? { label.isHidden ? nil : label.textColor }
    private var palette: Palette?

    /// The navigation of the HTML page being loaded and who is waiting for it (see `showHTML`).
    private var htmlNavigation: WKNavigation?
    private var htmlWaiter: CheckedContinuation<Bool, Never>?
    private var htmlLoadGeneration = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        canvas.isHidden = true
        addSubview(canvas)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.isHidden = true
        addSubview(imageView)
        label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 3
        label.isHidden = true
        addSubview(label)
        setAccessibilityIdentifier("preview-card")
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Diagrams sit on a padded card; images and HTML are drawn straight onto the page.
    var padding: CGFloat { mode == .diagram ? 16 : 0 }

    override func layout() {
        super.layout()
        web?.frame = bounds.insetBy(dx: padding, dy: padding)
        canvas.frame = bounds.insetBy(dx: padding, dy: padding)
        imageView.frame = bounds
        label.frame = bounds.insetBy(dx: 16, dy: 10)
    }

    /// Display-only web view: scripting is switched off entirely, and the delegate refuses every navigation but our own load.
    private func makeWeb() -> WKWebView {
        if let web { return web }
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let w = WKWebView(frame: bounds, configuration: config)
        w.setValue(false, forKey: "drawsBackground")
        w.setAccessibilityLabel("Rendered HTML")
        w.navigationDelegate = self
        addSubview(w, positioned: .below, relativeTo: imageView)
        web = w
        return w
    }

    func applyPalette(_ palette: Palette) {
        self.palette = palette
        layer?.backgroundColor = mode == .diagram ? palette.codeBackground.nsColor.cgColor : NSColor.clear.cgColor
        applyLabelColor()
    }

    private func applyLabelColor() {
        switch labelStyle {
        case .error: label.textColor = .systemRed
        case .note: label.textColor = palette?.secondaryText.nsColor ?? .secondaryLabelColor
        case .loading: label.textColor = .secondaryLabelColor
        }
    }

    private func setMode(_ mode: Mode, palette: Palette? = nil) {
        self.mode = mode
        if let palette { self.palette = palette }
        layer?.cornerRadius = mode == .diagram ? 12 : 0
        layer?.backgroundColor = mode == .diagram ? palette?.codeBackground.nsColor.cgColor : NSColor.clear.cgColor
        needsLayout = true
    }

    /// Shows a diagram's picture, drawn natively.
    func show(drawing: DiagramDrawing, kind: String, title: String?, palette: Palette) {
        setMode(.diagram, palette: palette)
        web?.isHidden = true; label.isHidden = true; imageView.isHidden = true
        canvas.drawing = drawing
        canvas.setDescription(kind: kind, title: title)
        canvas.isHidden = false
        naturalSize = MermaidSupport.Size(width: drawing.size.width, height: drawing.size.height)
    }

    func show(image: NSImage, palette: Palette) {
        setMode(.image, palette: palette)
        web?.isHidden = true; label.isHidden = true; canvas.isHidden = true
        canvas.drawing = nil
        imageView.isHidden = false
        imageView.image = image
        naturalSize = MermaidSupport.Size(width: image.size.width, height: image.size.height)
    }

    // MARK: HTML

    /// Renders `page` (see `HTMLSupport.page`) at `width` points and returns the height of its content in points, or `nil`
    /// if it did not load. The page cannot run scripts, and the delegate below refuses every navigation but this load.
    func showHTML(page: String, width: CGFloat, palette: Palette) async -> CGFloat? {
        setMode(.html, palette: palette)
        let web = makeWeb()
        label.isHidden = true; imageView.isHidden = true; canvas.isHidden = true; web.isHidden = false
        canvas.drawing = nil
        naturalSize = nil
        web.frame = NSRect(x: 0, y: 0, width: max(1, width), height: max(1, bounds.height))
        // Whoever was waiting for an earlier load is released; the navigation id keeps its late callbacks away from this one.
        htmlWaiter?.resume(returning: false)
        htmlWaiter = nil
        htmlLoadGeneration += 1
        let generation = htmlLoadGeneration
        let loaded: Bool = await withCheckedContinuation { cont in
            htmlWaiter = cont
            htmlNavigation = web.loadHTMLString(page, baseURL: nil)
            // A remote image that never answers must not hold the card back for ever: measure what is there.
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self, self.htmlLoadGeneration == generation else { return }
                self.finishHTMLLoad(true)
            }
        }
        guard loaded, !Task.isCancelled, generation == htmlLoadGeneration else { return nil }
        guard let value = try? await web.evaluateJavaScript(HTMLSupport.heightScript) else { return nil }
        guard let n = value as? NSNumber else { return nil }
        return CGFloat(truncating: n)
    }

    private func finishHTMLLoad(_ ok: Bool) {
        guard let waiter = htmlWaiter else { return }
        htmlWaiter = nil
        waiter.resume(returning: ok)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let id = navigation.map { ObjectIdentifier($0) }
        Task { @MainActor in
            if let id, let current = self.htmlNavigation, id == ObjectIdentifier(current) { self.finishHTMLLoad(true) }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let id = navigation.map { ObjectIdentifier($0) }
        Task { @MainActor in
            if let id, let current = self.htmlNavigation, id == ObjectIdentifier(current) { self.finishHTMLLoad(false) }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let id = navigation.map { ObjectIdentifier($0) }
        Task { @MainActor in
            if let id, let current = self.htmlNavigation, id == ObjectIdentifier(current) { self.finishHTMLLoad(false) }
        }
    }

    /// The document's HTML is untrusted: while it is shown nothing may navigate away from the page we loaded (links,
    /// `<meta http-equiv="refresh">`, frames, scripted navigation). Only our own `loadHTMLString` — a main-frame load of
    /// `about:blank` — is allowed.
    @MainActor
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard mode == .html else { return .allow }
        let scheme = navigationAction.request.url?.scheme?.lowercased()
        let isOurLoad = navigationAction.navigationType == .other && (navigationAction.targetFrame?.isMainFrame ?? true)
        return isOurLoad && (scheme == nil || scheme == "about") ? .allow : .cancel
    }

    /// Runs `script` in the page (for tests: the page itself cannot run scripts, the app can).
    func evaluate(_ script: String) async -> Any? {
        guard let web, let value = try? await web.evaluateJavaScript(script) else { return nil }
        return value
    }

    /// Bitmap of the web content (WebKit renders out of process, so view caching cannot see it). `nil` for a card without
    /// a web view showing: a diagram is drawn by the card itself.
    func webSnapshot() async -> NSImage? {
        guard let web, !web.isHidden else { return nil }
        return await withCheckedContinuation { cont in
            web.takeSnapshot(with: nil) { image, _ in cont.resume(returning: image) }
        }
    }

    private func showLabel(_ text: String, style: LabelStyle, palette: Palette) {
        setMode(.diagram, palette: palette)
        web?.isHidden = true; imageView.isHidden = true; canvas.isHidden = true
        canvas.drawing = nil
        naturalSize = nil
        labelStyle = style
        applyLabelColor()
        label.stringValue = text
        label.isHidden = false
    }

    /// "Diagram error — …", "Image not found — …": in the error colour.
    func showError(_ message: String, palette: Palette) {
        showLabel(message, style: .error, palette: palette)
    }

    /// A diagram type Downwrite does not draw (spec R18): a calm note in the secondary text colour, not an error.
    func showNote(_ message: String, palette: Palette) {
        showLabel(message, style: .note, palette: palette)
    }

    func showLoading(palette: Palette) {
        showLabel("Rendering…", style: .loading, palette: palette)
    }
}

// MARK: - Image loading

enum ImageLoader {
    /// The file `source` points to: an absolute or `~` path, a `file:` URL, or a path relative to the document's folder.
    /// `nil` for web URLs.
    static func fileURL(for source: String, base: URL?) -> URL? {
        let trimmed = source.trimmingCharacters(in: .whitespaces)
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" { return nil }
        let path = trimmed.removingPercentEncoding ?? trimmed
        if let u = URL(string: trimmed), u.scheme == "file" { return u }
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        if path.hasPrefix("~") { return URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
        return URL(fileURLWithPath: path, relativeTo: base)
    }

    /// Resolves `source` against the document's folder (relative paths) or loads it from the network.
    static func load(source: String, base: URL?) async -> NSImage? {
        guard let url = fileURL(for: source, base: base) else {
            guard let url = URL(string: source.trimmingCharacters(in: .whitespaces)),
                  let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
            return NSImage(data: data)
        }
        return await Task.detached { NSImage(contentsOf: url) }.value
    }

    /// The largest image file that is embedded into an HTML card.
    static let maxEmbeddedBytes = 8_000_000

    /// The image file at `url` as a `data:` URI with its size, or why it cannot be embedded: it is missing or unreadable, it is not an image
    /// type WebKit shows (a folder, a text file, a file whose bytes are not that image), or it is larger than ``maxEmbeddedBytes``. The type
    /// is checked before the size. The name only says what a file claims to be: a link named `banner.png` can lead anywhere, and the bytes
    /// of an exported file travel, so the bytes are checked too (the size is the target's, not the link's).
    static func embed(at url: URL) -> DocumentHTML.LocalImage {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return .notFound }
        guard !isDirectory.boolValue, let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
              let mime = type.preferredMIMEType else { return .notAnImage }
        let file = url.resolvingSymlinksInPath()
        guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return .notFound }
        guard size <= maxEmbeddedBytes else { return .tooLarge }
        guard let data = try? Data(contentsOf: file) else { return .notFound }
        guard looksLikeAnImage(data, of: type) else { return .notAnImage }
        return .image(dataURI: "data:\(mime);base64,\(data.base64EncodedString())", byteCount: data.count)
    }

    /// Whether `data` really is an image of `type`: an SVG has to contain an `<svg` element near its start, anything else has to be
    /// something the system's image decoder opens.
    private static func looksLikeAnImage(_ data: Data, of type: UTType) -> Bool {
        if type.conforms(to: .svg) { return String(decoding: data.prefix(4096), as: UTF8.self).lowercased().contains("<svg") }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    /// The image file at `url` as a `data:` URI, or `nil` if it is missing, too big or not an image type WebKit shows.
    static func dataURI(at url: URL) -> String? {
        if case .image(let uri, _) = embed(at: url) { return uri }
        return nil
    }
}

// MARK: - Overlay controller

/// Keeps one `DiagramView` per preview block, positions it under the block's last line, and tells the editor how
/// much vertical room to reserve there.
@MainActor
final class DiagramOverlay {
    private struct Entry {
        var kind: PreviewBlock.Kind
        /// The colours a diagram is drawn in (spec R12); `nil` for the other kinds.
        var theme: DiagramTheme?
        /// How an HTML card looks (palette, font); `nil` for the other kinds.
        var style: HTMLPageStyle?
        /// The width an HTML card was last rendered at: HTML reflows, so a different column width means a new height.
        var renderedWidth: CGFloat = 0
        var hasRendered = false
        /// A diagram card has shown a picture: it keeps the last one while the next is rendered, and never says "Rendering…".
        var shownPicture = false
        /// A render is under way (its result is filed under the entry's current key, so a changed key restarts it).
        var rendering = false
        var view: DiagramView
        var reserved: CGFloat
        var task: Task<Void, Never>?
        /// The folder relative image paths were resolved against when this card was last rendered. A card of an image or HTML block
        /// is rendered again when the document's folder changes (it was moved, saved elsewhere, or its URL arrived after the view).
        var base: URL?
        /// The card's place in the renderer's queue: one render in flight, the latest waiting.
        let slot = DiagramRenderer.Slot()

        init(kind: PreviewBlock.Kind, theme: DiagramTheme?, style: HTMLPageStyle?, view: DiagramView, reserved: CGFloat, base: URL?) {
            self.kind = kind; self.theme = theme; self.style = style; self.view = view; self.reserved = reserved; self.base = base
        }
    }

    private weak var textView: EditorTextView?
    private var entries: [Int: Entry] = [:]
    /// Local images already turned into `data:` URIs for HTML cards, by file path; reused while the file is unchanged.
    private var embeddedImages: [String: (stamp: Date?, uri: String)] = [:]
    var onReservedHeightsChanged: (() -> Void)?
    var baseURL: URL?
    private(set) var palette: Palette
    /// Source lines hidden by folds. A card whose block is in them is hidden: it reserves no room, takes no input and is left
    /// where it is, but is kept (and still renders), so it is there at once when the fold opens.
    private(set) var hiddenLines = FoldedLines()
    let renderer = DiagramRenderer.shared

    init(textView: EditorTextView, palette: Palette) {
        self.textView = textView
        self.palette = palette
        // CSV/TSV cards exist as views only near what is on screen, so scrolling decides which ones are drawn.
        if let clip = textView.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateTableViews() }
            }
        }
    }

    deinit {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
    }

    var reservedHeights: [Int: CGFloat] {
        var out = entries.filter { !hiddenLines.contains($0.key) }.mapValues(\.reserved)
        for (key, card) in tableCards where !hiddenLines.contains(key) { out[key] = card.reserved }
        return out
    }
    var diagramViews: [DiagramView] { entries.values.map(\.view) }
    /// Every card view, and whether it stays in the text view wherever it is (an HTML card, whose web view must keep measuring).
    var attachableViews: [(view: DiagramView, always: Bool)] {
        entries.values.map { e in
            if case .html = e.kind { return (e.view, true) }
            return (e.view, false)
        }
    }
    /// The card of the block starting at `firstLine` (tests).
    func card(firstLine: Int) -> DiagramView? { entries[firstLine]?.view }

    // MARK: CSV/TSV cards

    /// One CSV/TSV block's card: its table, its measurement for the current width and font (which is its reserved room, made
    /// synchronously), and a view only while the card is near the visible part of the document.
    private struct TableCard {
        var table: DataTable
        var layout: DataTableCardLayout
        var lastLine: Int
        var view: DataTableCardView?
        var reserved: CGFloat { layout.height + 14 }
    }

    private var tableCards: [Int: TableCard] = [:]
    private var tableStyle: DataTableCardStyle?
    /// Views that scrolled out of view, kept for the next card that scrolls in.
    private var tableViewPool: [DataTableCardView] = []
    private var scrollObserver: NSObjectProtocol?
    /// The most CSV/TSV card views alive at once, and the most kept aside for reuse.
    static let maxLiveTableCards = 24
    static let maxPooledTableCards = 6
    /// How many layouts were measured (for tests: a keystroke measures only the card of the block it changed).
    private(set) var tableLayoutsMeasured = 0
    /// How many cells were measured unwrapped (for tests: a width change measures none where the font stays the same).
    private(set) var tableCellWidthsMeasured = 0

    /// The live CSV/TSV card views (near the visible area, not folded away).
    var tableCardViews: [DataTableCardView] { tableCards.values.compactMap(\.view) }
    /// The card measurement of the block starting at `firstLine` (for tests).
    func tableCardLayout(firstLine: Int) -> DataTableCardLayout? { tableCards[firstLine]?.layout }
    func tableCardView(firstLine: Int) -> DataTableCardView? { tableCards[firstLine]?.view }

    /// Keeps one measured card per CSV/TSV block. A block whose table did not change (same source, so the same fingerprint) keeps
    /// its measurement and its view, wherever it moved; only a changed or new block is measured. Returns whether any room changed.
    private func syncTables(_ blocks: [(block: PreviewBlock, table: DataTable)], style: DataTableCardStyle?) -> Bool {
        let width = availableWidth
        var orphans: [Int: [Int]] = [:]          // fingerprint -> old first lines
        for (key, card) in tableCards { orphans[card.table.fingerprint, default: []].append(key) }
        let old = tableCards
        var next: [Int: TableCard] = [:]
        var changed = old.count != blocks.count
        func claim(_ table: DataTable, preferring line: Int) -> TableCard? {
            guard var keys = orphans[table.fingerprint], !keys.isEmpty else { return nil }
            let best = keys.indices.min { abs(keys[$0] - line) < abs(keys[$1] - line) }!
            let key = keys.remove(at: best)
            orphans[table.fingerprint] = keys
            guard let card = old[key], card.table == table else { return nil }
            return card
        }
        for (block, table) in blocks {
            if var card = claim(table, preferring: block.firstLine), let style, card.layout.style == style, abs(card.layout.width - width) < 0.5 {
                card.lastLine = block.lastLine
                next[block.firstLine] = card
                if old[block.firstLine]?.reserved != card.reserved { changed = true }
                continue
            }
            guard let style else { continue }
            let layout = DataTableCardLayout(table: table, style: style, width: width)
            tableLayoutsMeasured += 1
            tableCellWidthsMeasured += layout.cellWidthsMeasured
            next[block.firstLine] = TableCard(table: table, layout: layout, lastLine: block.lastLine, view: nil)
            if old[block.firstLine]?.reserved != layout.height + 14 { changed = true }
        }
        // Views of cards that are gone or were measured again go back to the pool; the visible ones are placed in `updateTableViews`.
        let liveViews = Set(next.values.compactMap { $0.view.map(ObjectIdentifier.init) })
        for card in old.values { if let v = card.view, !liveViews.contains(ObjectIdentifier(v)) { recycle(v) } }
        tableCards = next
        if let style { tableStyle = style }
        return changed
    }

    private func recycle(_ view: DataTableCardView) {
        view.removeFromSuperview()
        if tableViewPool.count < Self.maxPooledTableCards { tableViewPool.append(view) }
    }

    /// Measures every card again for the current column width (after a resize or the sidebar opening). Returns whether any room changed.
    /// During a live resize only the cards up to `reach` (see `EditorTextView.placementReach`); the rest when it ends.
    private func remeasureTablesIfWidthChanged(reach: Int? = nil) -> Bool {
        let width = availableWidth
        guard let style = tableStyle, tableCards.values.contains(where: { abs($0.layout.width - width) >= 0.5 }) else { return false }
        var changed = false
        for (key, card) in tableCards {
            if let reach, let analysis = lastAnalysis, card.lastLine < analysis.lines.count,
               analysis.lines[card.lastLine].range.location > reach { continue }
            guard abs(card.layout.width - width) >= 0.5 else { continue }
            // (Each cell's unwrapped width is kept from the last layout: measuring them again on every width step of a drag was
            // 26 ms of a real one, E5a.)
            let layout = DataTableCardLayout(table: card.table, style: style, width: width, reusing: card.layout)
            tableLayoutsMeasured += 1
            tableCellWidthsMeasured += layout.cellWidthsMeasured
            if layout.height != card.layout.height { changed = true }
            tableCards[key]?.layout = layout
            card.view?.show(layout)
        }
        return changed
    }

    /// Where the card of the block whose last line is `lastLine` goes: directly under that line's text, as wide as the column.
    private func tableCardFrame(lastLine: Int, card: TableCard, analysis: MarkdownAnalysis) -> NSRect? {
        guard let tv = textView, let lm = tv.layoutManager, let total = tv.textStorage?.length, total > 0,
              lastLine < analysis.lines.count else { return nil }
        let line = analysis.lines[lastLine]
        let glyph = lm.glyphIndexForCharacter(at: min(max(0, line.range.location), total - 1))
        let used = lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        return NSRect(x: tv.textContainerOrigin.x, y: used.maxY + tv.textContainerOrigin.y + 4, width: card.layout.width,
                      height: max(24, card.layout.height))
    }

    /// Gives a view to each CSV/TSV card near the visible area (a screen's height above and below it) and takes it from the others,
    /// laying out text only as far as the visible area reaches. Runs on every scroll and reposition; cheap when nothing changes.
    func updateTableViews() {
        guard let tv = textView, let lm = tv.layoutManager, let container = tv.textContainer, let analysis = lastAnalysis,
              analysis.length == (tv.textStorage?.length ?? -1), !tableCards.isEmpty else { return }
        let visible = tv.visibleRect
        let margin = max(visible.height, 200)
        let near = visible.insetBy(dx: 0, dy: -margin)
        // Lay out (contiguous layout: everything before it too) only as far as the bottom of the area near the screen.
        let origin = tv.textContainerOrigin
        let glyphs = lm.glyphRange(forBoundingRect: near.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let lastChar = glyphs.length > 0 ? lm.characterIndexForGlyph(at: NSMaxRange(glyphs) - 1) : 0
        var wanted: [(key: Int, frame: NSRect)] = []
        for key in tableCards.keys.sorted() {
            guard let card = tableCards[key], !hiddenLines.contains(key), card.lastLine < analysis.lines.count else { continue }
            if analysis.lines[card.lastLine].range.location > lastChar { break }
            guard let frame = tableCardFrame(lastLine: card.lastLine, card: card, analysis: analysis), frame.intersects(near) else { continue }
            wanted.append((key, frame))
        }
        if wanted.count > Self.maxLiveTableCards {
            // (Many tiny cards near the screen: the ones nearest its middle win.)
            wanted.sort { abs($0.frame.midY - visible.midY) < abs($1.frame.midY - visible.midY) }
            wanted = Array(wanted.prefix(Self.maxLiveTableCards))
        }
        let keep = Set(wanted.map(\.key))
        for (key, card) in tableCards where card.view != nil && !keep.contains(key) {
            recycle(card.view!)
            tableCards[key]?.view = nil
        }
        for (key, frame) in wanted {
            guard var card = tableCards[key] else { continue }
            if card.view == nil {
                let v = tableViewPool.popLast() ?? DataTableCardView(palette: palette)
                v.applyPalette(palette)
                v.show(card.layout)
                tv.addSubview(v)
                card.view = v
                tableCards[key] = card
            } else if card.view!.layout?.height != card.layout.height || card.view!.layout?.width != card.layout.width
                        || card.view!.layout?.shown != card.layout.shown {
                card.view!.show(card.layout)
            }
            if card.view!.frame != frame { card.view!.frame = frame }
        }
    }

    /// Shows and hides the cards to match the folds (call before `sync`, which also applies it to new cards).
    func setHiddenLines(_ lines: FoldedLines) {
        hiddenLines = lines
        for (key, e) in entries where e.view.isHidden != lines.contains(key) { e.view.isHidden = lines.contains(key) }
        for (key, card) in tableCards where lines.contains(key) && card.view != nil {
            recycle(card.view!)
            tableCards[key]?.view = nil
        }
    }

    func setPalette(_ p: Palette) {
        palette = p
        entries.values.forEach { $0.view.applyPalette(p) }
        tableCards.values.forEach { $0.view?.applyPalette(p) }
    }

    private var availableWidth: CGFloat { textView?.expectedColumnWidth ?? 600 }

    /// Whether what a card shows depends on the document's folder (relative image paths): everything but a diagram.
    private func dependsOnBase(_ kind: PreviewBlock.Kind) -> Bool {
        if case .mermaid = kind { return false }
        return true
    }

    /// Shows a card for each block and drops the cards of blocks that are gone. Diagrams are drawn in the theme of the
    /// current palette; `style` is how HTML blocks are drawn. A different theme or style renders them again.
    func sync(blocks allBlocks: [PreviewBlock], style: HTMLPageStyle, tableStyle: DataTableCardStyle? = nil) {
        guard let tv = textView else { return }
        let theme = palette.diagramTheme()
        // CSV/TSV cards are measured here and drawn natively; their room is ready before this returns, so the caller's restyle
        // reserves it (no callback). Everything else is a rendered card below.
        var tables: [(block: PreviewBlock, table: DataTable)] = []
        var blocks: [PreviewBlock] = []
        for b in allBlocks {
            switch b.kind {
            case .dataTable(let t): tables.append((b, t))
            case .math: continue                                    // drawn by the math overlay
            default: blocks.append(b)
            }
        }
        _ = syncTables(tables, style: tableStyle ?? self.tableStyle)
        // Cards are filed under their block's first line, which moves whenever a line is typed above them. Each block takes,
        // in this order: the card at its own line if it shows the same thing; else the nearest card that shows the same thing
        // (the block moved: the card moves with it instead of being rendered again, and no other block's card stands in for
        // it meanwhile); else the card left at its own line (the block itself was edited: it keeps the old picture while the
        // new one renders); else a new card. What is left is dropped.
        struct Want { let block: PreviewBlock; let theme: DiagramTheme?; let style: HTMLPageStyle? }
        let wants = blocks.map { block -> Want in
            switch block.kind {
            case .html: return Want(block: block, theme: nil, style: style)
            case .mermaid: return Want(block: block, theme: theme, style: nil)
            case .image, .dataTable, .math: return Want(block: block, theme: nil, style: nil)  // (no `.dataTable` or `.math` gets here)
            }
        }
        func same(_ e: Entry, _ w: Want) -> Bool {
            e.kind == w.block.kind && e.theme == w.theme && e.style == w.style && (!dependsOnBase(w.block.kind) || e.base == baseURL)
        }
        let old = entries
        var claimed = Set<Int>()
        var source: [Int: Int] = [:]                        // block's first line → the old line of the card it takes
        for w in wants {
            let line = w.block.firstLine
            if let e = old[line], same(e, w) { source[line] = line; claimed.insert(line) }
        }
        for w in wants where source[w.block.firstLine] == nil {
            let line = w.block.firstLine
            if let moved = old.filter({ !claimed.contains($0.key) && same($0.value, w) })
                .min(by: { (abs($0.key - line), $0.key) < (abs($1.key - line), $1.key) }) {
                source[line] = moved.key; claimed.insert(moved.key)
            }
        }
        for w in wants where source[w.block.firstLine] == nil {
            let line = w.block.firstLine
            if old[line] != nil, !claimed.contains(line) { source[line] = line; claimed.insert(line) }
        }
        for (key, gone) in old where !claimed.contains(key) {
            gone.task?.cancel()
            gone.view.removeFromSuperview()
        }
        entries = [:]
        for w in wants {
            guard let from = source[w.block.firstLine], let e = old[from] else { continue }
            e.view.isHidden = hiddenLines.contains(w.block.firstLine)
            entries[w.block.firstLine] = e
        }
        var changed = false
        for w in wants {
            let line = w.block.firstLine
            if let from = source[line], var e = entries[line] {
                if same(e, w) {
                    // (A moved card's render files its result under the old line: start it again under the new one.)
                    if from != line, e.rendering, start(line) { changed = true }
                    continue
                }
                e.task?.cancel()
                // Typing in a diagram's source waits for a pause; a new theme draws at once (from the cache if it can).
                let edited = e.kind != w.block.kind && e.hasRendered
                e.kind = w.block.kind; e.theme = w.theme; e.style = w.style; e.base = baseURL
                entries[line] = e
                if start(line, debounce: edited) { changed = true }
            } else {
                let v = DiagramView(frame: NSRect(x: 0, y: 0, width: availableWidth, height: 100))
                v.isHidden = hiddenLines.contains(line)
                v.applyPalette(palette)
                // (An HTML card shows nothing, and keeps no room, until it knows how tall it is; a diagram says "Rendering…" only
                // if its picture takes a while.)
                if case .image = w.block.kind { v.showLoading(palette: palette) }
                // An HTML card stays in the text view (its web view measures the page); every other card goes in once it is placed near
                // the screen (`EditorCoordinator.updateCardAttachment`) and waits parked until then.
                if w.style != nil { tv.addSubview(v) } else { v.isParked = true }
                entries[line] = Entry(kind: w.block.kind, theme: w.theme, style: w.style, view: v,
                                      reserved: w.style == nil ? 72 : 0, base: baseURL)
                changed = true
                start(line)
            }
        }
        if changed { onReservedHeightsChanged?() }
    }

    /// `html` with its local images embedded as `data:` URIs, so the page never needs file access.
    private func inlineLocalImages(in html: String, base: URL?) async -> String {
        var map: [String: String] = [:]
        for source in HTMLSupport.imageSources(in: html) where HTMLSupport.isLocalSource(source) {
            guard let url = ImageLoader.fileURL(for: source, base: base) else { continue }
            let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let hit = embeddedImages[url.path], hit.stamp == stamp { map[source] = hit.uri; continue }
            let uri = await Task.detached(priority: .userInitiated) { ImageLoader.dataURI(at: url) }.value
            guard let uri else { continue }
            if embeddedImages.count > 64 { embeddedImages.removeAll() }
            embeddedImages[url.path] = (stamp, uri)
            map[source] = uri
        }
        return HTMLSupport.replacingImageSources(in: html, with: map)
    }

    /// How long typing in an HTML block or a diagram's source waits before the card is rendered again.
    private static let htmlDebounce: UInt64 = 150_000_000
    /// How long a diagram card that has never shown a picture waits before it says "Rendering…".
    private static let loadingDelay: UInt64 = 100_000_000

    /// Shows a diagram's result on its card. Returns whether the room the card reserves changed (the caller tells the
    /// editor, which restyles the block's last line only then).
    private func apply(_ rendered: RenderedDiagram, key: Int) -> Bool {
        guard var e = entries[key] else { return false }
        var reserved: CGFloat = 56
        switch rendered.result {
        case let .svg(_, kind, title):
            if let drawing = rendered.drawing {
                e.view.show(drawing: drawing, kind: kind, title: title, palette: palette)
                let natural = e.view.naturalSize ?? .init(width: 400, height: 240)
                let fit = MermaidSupport.fittedSize(natural, maxWidth: Double(availableWidth - 2 * e.view.padding))
                reserved = CGFloat(fit.height) + 2 * e.view.padding + 14
                e.shownPicture = true
            } else {
                e.view.showError("Diagram error — the picture could not be drawn", palette: palette)
            }
        case .unsupported(let kind):
            e.view.showNote(MermaidSupport.unsupportedNote(kind: kind), palette: palette)
        case .syntaxError(let message):
            e.view.showError("Diagram error — " + message, palette: palette)
        }
        let old = e.reserved
        e.reserved = reserved
        e.hasRendered = true
        e.rendering = false
        entries[key] = e
        return old != reserved
    }

    /// Renders the card at `key` again. A diagram whose picture is cached is shown at once, and the return value says
    /// whether its reserved room changed; everything else finishes later and reports its own change.
    @discardableResult
    private func start(_ key: Int, debounce: Bool = false) -> Bool {
        guard let entry = entries[key] else { return false }
        entry.task?.cancel()
        let kind = entry.kind, style = entry.style
        let firstRender = !entry.hasRendered
        let width = availableWidth
        if case .mermaid(let source) = kind, let theme = entry.theme, !debounce,
           let hit = renderer.cached(source: source, theme: theme) {
            entries[key]?.task = nil
            return apply(hit, key: key)
        }
        if case .html = kind { entries[key]?.renderedWidth = width }
        entries[key]?.rendering = true
        let base = baseURL ?? textView?.window?.representedURL?.deletingLastPathComponent()
        entries[key]?.task = Task { [weak self] in
            var reserved: CGFloat = 56
            var card: DiagramView?
            switch kind {
            case .mermaid(let source):
                if debounce { try? await Task.sleep(nanoseconds: Self.htmlDebounce) }      // typing in the source
                guard !Task.isCancelled, let self, let e = self.entries[key], e.kind == kind, let theme = e.theme else { return }
                // The old picture stays while the new one is drawn; a card that has none says so if it takes a while.
                var loading: Task<Void, Never>?
                if !e.shownPicture {
                    loading = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: Self.loadingDelay)
                        guard !Task.isCancelled, let self, let e = self.entries[key], e.kind == kind, !e.shownPicture else { return }
                        e.view.showLoading(palette: self.palette)
                    }
                }
                let rendered = await self.renderer.render(source: source, theme: theme, slot: e.slot)
                loading?.cancel()
                guard let rendered, !Task.isCancelled, let now = self.entries[key], now.kind == kind, now.theme == theme else { return }
                if self.apply(rendered, key: key) { self.onReservedHeightsChanged?() }
                self.reposition(analysis: self.lastAnalysis)
                return
            case .image(let source, _):
                let image = await ImageLoader.load(source: source, base: base)
                guard !Task.isCancelled, let self, let e = self.entries[key], e.kind == kind else { return }
                card = e.view
                if let image, image.size.width > 0, image.size.height > 0 {
                    e.view.show(image: image, palette: self.palette)
                    let fit = MermaidSupport.fittedSize(.init(width: image.size.width, height: image.size.height),
                                                        maxWidth: Double(self.availableWidth), maxHeight: 560)
                    reserved = CGFloat(fit.height) + 14
                } else {
                    e.view.showError("Image not found — " + source, palette: self.palette)
                }
            case .math:
                return
            case .dataTable:
                return                                     // (never an entry: see `syncTables`)
            case .html(let source):
                if !firstRender { try? await Task.sleep(nanoseconds: Self.htmlDebounce) }      // typing in the block
                guard !Task.isCancelled, let self, let style, self.entries[key]?.kind == kind, self.entries[key]?.style == style else { return }
                let body = await self.inlineLocalImages(in: source, base: base)
                guard !Task.isCancelled, let view = self.entries[key]?.view, self.entries[key]?.kind == kind else { return }
                let height = await view.showHTML(page: HTMLSupport.page(body: body, style: style), width: width, palette: self.palette)
                guard !Task.isCancelled, let e = self.entries[key], e.kind == kind, e.style == style else { return }
                card = e.view
                if let height, height >= 2 {
                    reserved = min(height, 20_000) + 14
                } else {
                    e.view.showError(height == nil ? "Could not render this HTML" : "Nothing to show — this HTML draws no content", palette: self.palette)
                }
            }
            guard let self, var e = self.entries[key], let card, card === e.view else { return }
            let old = e.reserved
            e.reserved = reserved
            e.hasRendered = true
            e.rendering = false
            self.entries[key] = e
            if old != reserved { self.onReservedHeightsChanged?() }
            self.reposition(analysis: self.lastAnalysis)
        }
        return false
    }

    private var lastAnalysis: MarkdownAnalysis?

    /// Places every card just below its block. Call after layout changes.
    func reposition(analysis: MarkdownAnalysis?) {
        lastAnalysis = analysis
        // (Nil unless the window is being resized live: then everything. Asked only when there are cards: it lays text out.)
        let reach = entries.isEmpty && tableCards.isEmpty ? nil : textView?.placementReach()
        if remeasureTablesIfWidthChanged(reach: reach) { onReservedHeightsChanged?() }
        updateTableViews()
        guard let tv = textView, let lm = tv.layoutManager, let analysis else { return }
        let origin = tv.textContainerOrigin
        let width = availableWidth
        let total = tv.textStorage?.length ?? 0
        guard total > 0 else { return }
        for block in analysis.previewBlocks {
            if case .dataTable = block.kind { continue }
            guard let e = entries[block.firstLine], block.lastLine < analysis.lines.count, !hiddenLines.contains(block.firstLine) else { continue }
            let line = analysis.lines[block.lastLine]
            if let reach, line.range.location > reach { e.view.isParked = true; continue }
            e.view.isParked = false
            // HTML reflows with the column: after the sidebar opens or the window is resized, measure again.
            if case .html = e.kind, e.hasRendered, abs(e.renderedWidth - width) > 0.5 { start(block.firstLine) }
            // Non-contiguous layout can report stale estimates for unlaid text; make everything above the card exact.
            lm.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(total, NSMaxRange(line.range))))
            let glyph = lm.glyphIndexForCharacter(at: min(max(0, line.range.location), total - 1))
            // The fragment rect of the block's last line includes the paragraph spacing we reserved for the card,
            // so anchor to the *used* rect (the text itself) and let the card fill the reserved space beneath it.
            let frag = lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let height = max(24, e.reserved - 14)
            var w = width
            if e.view.isImage, let n = e.view.naturalSize {
                let fit = MermaidSupport.fittedSize(n, maxWidth: Double(width), maxHeight: 560)
                w = CGFloat(fit.width)
            }
            let frame = NSRect(x: origin.x, y: frag.maxY + origin.y + 4, width: w, height: height)
            if e.view.frame != frame { e.view.frame = frame; e.view.needsLayout = true }
        }
        tv.coordinator?.updateCardAttachment()
    }

    /// Disagreements between the cards and the text they belong to — a card that is not directly under its block's last line,
    /// an HTML card that is not as wide as the column, cards that overlap. Empty when everything is in place.
    /// `lines`: only the blocks whose last line is in it (what is in view; nil checks every block).
    func layoutProblems(analysis: MarkdownAnalysis, lines: ClosedRange<Int>? = nil) -> [String] {
        guard let tv = textView, let lm = tv.layoutManager, let storage = tv.textStorage, storage.length > 0,
              analysis.length == storage.length else { return [] }
        var out: [String] = []
        var previousBottom = -CGFloat.infinity
        for block in analysis.previewBlocks {
            if let lines, !lines.contains(block.lastLine) { continue }
            if case .dataTable = block.kind {
                // A CSV/TSV card is checked while it has a view (near the screen): under its block, as wide as the column, tall
                // enough for its rows, and inside the room its block reserves.
                guard let card = tableCards[block.firstLine], let view = card.view, !hiddenLines.contains(block.firstLine),
                      let expected = tableCardFrame(lastLine: block.lastLine, card: card, analysis: analysis) else { continue }
                let frame = view.frame
                if abs(frame.minY - expected.minY) > 1 { out.append("card for line \(block.firstLine) is at y \(Int(frame.minY)), its text ends at \(Int(expected.minY))") }
                if abs(frame.width - availableWidth) > 1 { out.append("table card for line \(block.firstLine) is \(Int(frame.width)) pt wide, the column \(Int(availableWidth))") }
                if frame.height + 0.5 < card.layout.height { out.append("table card for line \(block.firstLine) is \(Int(frame.height)) pt tall, its rows \(Int(card.layout.height))") }
                if frame.minY < previousBottom - 0.5 { out.append("card for line \(block.firstLine) overlaps the one above it") }
                previousBottom = frame.maxY
                continue
            }
            guard let e = entries[block.firstLine], e.hasRendered, block.lastLine < analysis.lines.count,
                  !hiddenLines.contains(block.firstLine) else { continue }
            let line = analysis.lines[block.lastLine]
            lm.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(storage.length, NSMaxRange(line.range))))
            let glyph = lm.glyphIndexForCharacter(at: min(max(0, line.range.location), storage.length - 1))
            let used = lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let expectedY = used.maxY + tv.textContainerOrigin.y + 4
            let frame = e.view.frame
            if abs(frame.minY - expectedY) > 1 { out.append("card for line \(block.firstLine) is at y \(Int(frame.minY)), its text ends at \(Int(expectedY))") }
            if e.view.isHTML, abs(frame.width - availableWidth) > 1 { out.append("HTML card for line \(block.firstLine) is \(Int(frame.width)) pt wide, the column \(Int(availableWidth))") }
            if frame.minY < previousBottom - 0.5 { out.append("card for line \(block.firstLine) overlaps the one above it") }
            previousBottom = frame.maxY
        }
        return out
    }
}
