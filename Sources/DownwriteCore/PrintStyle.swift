import Foundation

/// The one fixed light style of an exported or printed document (R17 to R20). It uses the light palette whatever the window looks like,
/// names only fonts every Mac has, and loads nothing.
public enum PrintStyle {
    /// The most columns of one table that get a width of their own on paper (`--w1` … in the table's `style`). A table with more is laid out
    /// with equal columns, because weights for only the first few would squeeze the rest.
    public static let maxWeightedColumns = 32

    /// The `style` value that gives each column of a table its weight on paper, from the length of its longest line (`--w1:12;--w2:4`):
    /// within 4…40, and empty for a table of more than ``maxWeightedColumns`` columns. GFM tables and CSV/TSV tables both use it.
    public static func columnWeights(_ longest: [Int]) -> String {
        guard longest.count <= maxWeightedColumns else { return "" }
        return longest.enumerated().map { "--w\($0.offset + 1):\(min(max($0.element, 4), 40))" }.joined(separator: ";")
    }

    private static let sansSerif = "-apple-system,BlinkMacSystemFont,\"Segoe UI\",Roboto,Helvetica,Arial,sans-serif"
    private static let monospace = "ui-monospace,Menlo,Consolas,\"Liberation Mono\",monospace"

    /// The class names the export page's own stylesheet uses (every class selector in it, either target), plus `toc`; a class in a
    /// heading's attribute block that is one of these, or starts with `dw-` or `callout`, is dropped from the exported heading so a
    /// document cannot borrow the page's look (`{.keep}`, `{.dw-table}`).
    public static let reservedClassNames: Set<String> = {
        var names: Set<String> = ["toc"]
        let pattern = try! NSRegularExpression(pattern: "\\.([A-Za-z_][A-Za-z0-9_-]*)")
        for css in [css(for: .screen), css(for: .print)] {
            let ns = NSString(string: css)
            for m in pattern.matches(in: css, range: NSRange(location: 0, length: ns.length)) { names.insert(ns.substring(with: m.range(at: 1))) }
        }
        return names
    }()

    /// Whether `name` may not be carried into the export as a heading class: `reservedClassNames`, and anything starting `dw-` or `callout`.
    public static func isReservedClass(_ name: String) -> Bool {
        reservedClassNames.contains(name) || name.hasPrefix("dw-") || name.hasPrefix("callout")
    }

    public static func css(for target: DocumentHTML.Target) -> String {
        let p = Palette.palette(for: .light)
        let isPrint = target == .print
        var rules: [String] = [
            ":root{color-scheme:light}",
            "body{margin:0;background:#ffffff;color:\(p.text.css);font-family:\(sansSerif);font-size:\(isPrint ? "11pt" : "16px");line-height:1.5;"
                + "overflow-wrap:break-word;-webkit-print-color-adjust:exact;print-color-adjust:exact}",
            isPrint ? "main{display:block;max-width:none;margin:0;padding:0}" : "main{display:block;max-width:46em;margin:0 auto;padding:24px}",
            "main>:first-child,main>.keep:first-child>:first-child{margin-top:0}main>:last-child{margin-bottom:0}",

            "h1,h2,h3,h4,h5,h6{line-height:1.25;font-weight:650;margin:1.4em 0 .5em}",
            "h1{font-size:2em}h2{font-size:1.55em}h3{font-size:1.3em}h4{font-size:1.15em}h5{font-size:1em}h6{font-size:.9em}",
            "p,ul,ol,dl,pre,blockquote,details,.dw-table,.dw-diagram{margin:0 0 .8em}",
            "ul,ol{padding-left:1.6em}li{margin:.15em 0}li>ul,li>ol{margin-bottom:0}",
            // A `[TOC]` placeholder: a plain nested list of links, indented per level.
            "nav.toc{margin:0 0 .8em}nav.toc ul{list-style:none;padding-left:0;margin:0}nav.toc ul ul{padding-left:1.4em}nav.toc a[href]{text-decoration:none}",
            "dt{font-weight:700}dd{margin:0 0 .3em 1.6em}",
            "summary{font-weight:600}",
            "a[href]{color:\(p.link.css);text-decoration:underline}",
            "mark{background:\(p.highlightBackground.css);color:inherit;border-radius:3px;padding:0 .1em}",
            "blockquote{border-left:3px solid \(p.quoteBar.css);padding:0 0 0 1em}",
            "hr{border:0;border-top:1px solid \(p.rule.css);margin:1.4em 0}",

            "code,kbd,samp,pre{font-family:\(monospace);font-size:90%}",
            "code,kbd,samp{background:\(p.inlineCodeBackground.css);border-radius:4px;padding:.1em .35em}",
            "pre{background:\(p.codeBackground.css);color:\(p.codeText.css);border-radius:9px;padding:.8em 1em;"
                + (isPrint ? "white-space:pre-wrap;overflow-wrap:anywhere;overflow:visible}" : "white-space:pre;overflow-x:auto}"),
            "pre code{background:none;padding:0;border-radius:0;font-size:100%}",

            "table{border-collapse:collapse}",
            "th,td{border:1px solid \(p.rule.css);padding:.35em .7em;vertical-align:top}",
            "th{background:\(p.codeBackground.css);font-weight:600}",
            isPrint ? ".dw-table{overflow:visible}" : ".dw-table{overflow-x:auto}",

            "img{max-width:100%;height:auto}",
            ".dw-diagram{text-align:center}.dw-diagram svg{max-width:100%;height:auto}",
            // A formula is inline SVG sized in em, so it follows the text around it; a display block is centred and never wider than
            // the column (`height:auto` keeps the drawing's proportions when `max-width` narrows it). A formula shown as typed is code.
            "svg.math{max-width:100%;height:auto;overflow:visible}",
            ".math-block{text-align:center;margin:0 0 .8em}",
            ".math-error{white-space:pre-wrap}",
            ".dw-missing,.dw-note{color:\(p.secondaryText.css);font-style:italic}",

            // A task item draws its own box and tick, so the look is the same on screen, on paper and in a PDF.
            "ul>li.task{list-style:none;margin-left:-1.4em}",
            ".box{display:inline-block;width:.95em;height:.95em;border:1.5px solid \(p.accent.css);border-radius:.2em;"
                + "vertical-align:-.15em;margin-right:.55em;position:relative}",
            ".done>.box{background:\(p.accent.css)}",
            ".done>.box::after{content:\"\";position:absolute;left:.26em;top:.02em;width:.22em;height:.5em;border:solid #ffffff;"
                + "border-width:0 .13em .13em 0;transform:rotate(45deg)}",
            ".done>.t{color:\(p.secondaryText.css);text-decoration:line-through}",
        ]

        // Footnotes (footnotes spec R16): a reference is small and raised without making its line taller, the notes come after a thin rule
        // in a smaller font, and the links between them are not underlined. On paper they are endnotes: WebKit has no footnote area.
        rules += [
            "sup.footnote-ref{font-size:.75em;line-height:0;position:relative;top:-.5em;vertical-align:baseline}",
            "sup.footnote-ref a,a.footnote-backref{text-decoration:none}",
            "section.footnotes{margin-top:2em;border-top:1px solid \(p.rule.css);padding-top:.8em;font-size:.85em}",
            "section.footnotes ol{padding-left:1.6em}section.footnotes li>:last-child{margin-bottom:.3em}",
            "a.footnote-backref sup{font-size:.75em;line-height:0}",
        ]

        // A callout is a quote whose bar and first line (the type name, then the title) take the kind's colour from the same function the
        // editor uses, on the fixed light palette. No icon: the name carries the type.
        for kind in CalloutKind.allCases {
            let colour = p.calloutColor(kind).css
            rules.append("blockquote.callout-\(kind.rawValue){border-left-color:\(colour)}")
            rules.append(".callout-\(kind.rawValue) .callout-title{color:\(colour);font-weight:700;margin:0 0 .35em}")
        }

        // Highlighted code (`HighlightMarkup`): the light theme's token colours whatever the window uses; comments are also italic here,
        // where wrapping is not the editor's to keep.
        let tokens = p.tokens
        for kind in TokenKind.allCases {
            rules.append(".\(HighlightMarkup.className(kind)){color:\(tokens[kind].css)" + (kind == .comment ? ";font-style:italic}" : "}"))
        }

        // What the page may not do across a page break. A heading's `break-after: avoid` is only honoured by some engines, so a heading
        // is also wrapped with the block after it in `.keep` (R19).
        var paper = [
            "h1,h2,h3,h4,h5,h6{break-after:avoid;page-break-after:avoid}",
            ".keep,tr,li.task,blockquote,.dw-diagram,img,.math-block{break-inside:avoid;page-break-inside:avoid}",
            "p,li,pre{orphans:2;widows:2}",
            // 15 cm is a page's height on the smallest page the print panel offers (A4 on its side): WebKit ignores the orientation in CSS
            // (`vh` and `@media (orientation)` do not follow the page), and a taller figure would be cut instead of scaled to fit.
            "img,.dw-diagram svg{max-height:15cm}",
            // An image with a `width` of its own keeps it while `max-height` cuts its height, so without this it would be squashed.
            "img{object-fit:contain}",
        ]
        if isPrint {
            rules += paper
            // WebKit's print engine cuts a real table row between the lines of a tall cell whatever `break-inside` says, but keeps a
            // block-level box whole. So on paper only, a table is a column of flex rows. Column widths come from the weights the table
            // carries (`--w1` …), and the borders are thinned so adjacent cells do not double them.
            rules += [
                "table,thead,tbody{display:block}",
                "tr{display:flex}",
                "th,td{display:block;flex:1 1 0px;min-width:0;overflow-wrap:anywhere}",
                "td+td,th+th{border-left:0}",
                "tr+tr>td,tr+tr>th,thead+tbody>tr:first-child>td{border-top:0}",
            ]
            rules += (1...maxWeightedColumns).map { "th:nth-child(\($0)),td:nth-child(\($0)){flex-grow:var(--w\($0),1)}" }
        } else {
            // The HTML file printed from a browser: the same rules, on a page with margins of its own and no column.
            paper += ["pre{white-space:pre-wrap;overflow-wrap:anywhere;overflow:visible}", ".dw-table{overflow:visible}",
                      "body{font-size:11pt}", "main{max-width:none;margin:0;padding:0}", "@page{margin:20mm}"]
            rules.append("@media print{" + paper.joined() + "}")
        }
        return rules.joined()
    }
}
