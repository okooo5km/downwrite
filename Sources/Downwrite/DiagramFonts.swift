import AppKit
import CoreText
import DownwriteCore

/// The bundled Inter faces the native Mermaid diagrams are drawn with (spec "Font", plan D8).
///
/// The files are a Latin subset of Inter (SIL OFL 1.1, `ThirdParty/Inter-OFL.txt`) in `Resources` as `.woff2`; CoreText
/// registers woff2 directly, so the same four files serve the canvas and the export's `@font-face` block. Registration is
/// for this process only, lazy and done once (`ensureRegistered()`), because XCTest never runs the app's launch code. A
/// missing or unreadable file never crashes: that weight falls back to the system font.
enum DiagramFonts {
    static let family = "Inter"

    /// The bundled faces, lightest first: the weights the diagram renderer uses.
    static let files: [(weight: Int, name: String)] = [
        (400, "Inter-Regular"), (500, "Inter-Medium"), (600, "Inter-SemiBold"), (700, "Inter-Bold"),
    ]

    private struct Face {
        let weight: Int
        let url: URL
        let descriptor: CTFontDescriptor
    }

    /// Registered faces by weight; built on first use (a `static let` initialiser runs once, thread-safely).
    private static let registered: [Int: Face] = {
        var faces: [Int: Face] = [:]
        for file in files {
            guard let url = AppResources.url(file.name, "woff2"),
                  let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
                  let descriptor = descriptors.first else { continue }
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                let code = error.map { CFErrorGetCode($0.takeRetainedValue()) } ?? 0
                // Already registered (another copy of this code in the process got there first) is fine.
                guard code == CTFontManagerError.alreadyRegistered.rawValue else { continue }
            }
            faces[file.weight] = Face(weight: file.weight, url: url, descriptor: descriptor)
        }
        return faces
    }()

    /// Registers the bundled faces for this process. Cheap after the first call.
    static func ensureRegistered() {
        _ = registered
    }

    /// The bundled weight nearest to `weight` (a tie goes to the heavier face, as the width table does).
    static func nearestWeight(_ weight: Int) -> Int {
        var best = files[0].weight
        for file in files where abs(file.weight - weight) <= abs(best - weight) {
            best = file.weight
        }
        return best
    }

    /// Inter at `size` and the bundled weight nearest to `weight`, built from the bundled file itself (so an Inter
    /// installed on the Mac is never picked instead); the system font of that weight if the file is missing. Glyphs the
    /// subset lacks come from CoreText's usual fallback cascade.
    static func font(size: CGFloat, weight: Int) -> NSFont {
        let nearest = nearestWeight(weight)
        if let face = registered[nearest] {
            return CTFontCreateWithFontDescriptor(face.descriptor, size, nil) as NSFont
        }
        let system: NSFont.Weight
        switch nearest {
        case ..<450: system = .regular
        case ..<550: system = .medium
        case ..<650: system = .semibold
        default: system = .bold
        }
        return NSFont.systemFont(ofSize: size, weight: system)
    }

    /// The bundled file for a weight, if it is there (tests and diagnostics).
    static func fileURL(weight: Int) -> URL? {
        registered[nearestWeight(weight)]?.url
    }

    /// The four faces' bytes for the export's `@font-face` block, read once. Faces whose file is missing are left out.
    static let faces: [DocumentHTML.FontFace] = files.compactMap { file in
        guard let url = AppResources.url(file.name, "woff2"), let data = try? Data(contentsOf: url) else { return nil }
        return DocumentHTML.FontFace(family: family, weight: file.weight, mime: "font/woff2", data: data)
    }
}
