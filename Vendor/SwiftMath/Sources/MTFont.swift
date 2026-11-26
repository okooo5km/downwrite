
import Foundation
import CoreText

//
//  Created by Mike Griebling on 2022-12-31.
//  Translated from an Objective-C implementation by Kostub Deshmukh.
//
//  This software may be modified and distributed under the terms of the
//  MIT license. See the LICENSE file for details.
//

public class MTFont {

    var defaultCGFont: CGFont!
    var ctFont: CTFont!
    var mathTable: MTFontMathTable?
    var rawMathTable: NSDictionary?

    /// Fallback font for characters not supported by the main math font.
    /// Defaults to the system font at the same size. This is particularly useful
    /// for rendering text in \text{} commands with characters outside the math font's coverage
    /// (e.g., Chinese, Japanese, Korean, emoji, etc.)
    public var fallbackFont: CTFont?

    init() {}
    
    /// `MTFont(fontWithName:)` does not load the complete math font, it only has about half the glyphs of the full math font.
    /// In particular it does not have the math italic characters which breaks our variable rendering.
    /// So we first load a CGFont from the file and then convert it to a CTFont.
    // DOWNWRITE PATCH P1: fonts come from the host app (`fontFile`), not from a SwiftPM resource bundle,
    // and a missing or unreadable file makes the initialiser fail instead of trapping on a force unwrap.
    convenience init?(fontWithName name: String, size:CGFloat) {
        self.init()
        //print("Loading font \(name)")
        guard let fontPath = MTFont.fontFile(name, "otf")?.path,
              let fontDataProvider = CGDataProvider(filename: fontPath),
              let cgFont = CGFont(fontDataProvider) else { return nil }
        self.defaultCGFont = cgFont
        //print("Num glyphs: \(self.defaultCGFont.numberOfGlyphs)")
        
        self.ctFont = CTFontCreateWithGraphicsFont(self.defaultCGFont, size, nil, nil);
        
        //print("Loading associated .plist")
        guard let mathTablePlist = MTFont.fontFile(name, "plist"),
              let rawMathTable = NSDictionary(contentsOf: mathTablePlist) else { return nil }
        self.rawMathTable = rawMathTable
        self.mathTable = MTFontMathTable(withFont:self, mathTable:rawMathTable)
    }
    
    /// DOWNWRITE PATCH P1: where a font file (`latinmodern-math` + `otf`/`plist`) is. Set once by the host before typesetting.
    nonisolated(unsafe) public static var fontFile: (String, String) -> URL? = { _, _ in nil }
    
    /** Returns a copy of this font but with a different size. */
    public func copy(withSize size: CGFloat) -> MTFont {
        let newFont = MTFont()
        newFont.defaultCGFont = self.defaultCGFont
        newFont.ctFont = CTFontCreateWithGraphicsFont(self.defaultCGFont, size, nil, nil)
        newFont.rawMathTable = self.rawMathTable
        newFont.mathTable = MTFontMathTable(withFont: newFont, mathTable: newFont.rawMathTable!)
        return newFont
    }
    
    func get(nameForGlyph glyph:CGGlyph) -> String {
        let name = defaultCGFont.name(for: glyph) as? String
        return name ?? ""
    }
    
    func get(glyphWithName name:String) -> CGGlyph {
        defaultCGFont.getGlyphWithGlyphName(name: name as CFString)
    }
    
    /** The size of this font in points. */
    public var fontSize:CGFloat { CTFontGetSize(self.ctFont) }
    
    deinit {
        self.ctFont = nil
        self.defaultCGFont = nil
    }
    
}
