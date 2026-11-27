
//
//  Created by Mike Griebling on 2022-12-31.
//  Translated from an Objective-C implementation by Kostub Deshmukh.
//
//  This software may be modified and distributed under the terms of the
//  MIT license. See the LICENSE file for details.
//

import Foundation

public class MTFontManager {
    
    /// The shared font manager. A constant, so that apps built with Swift 6 can use it (it was a
    /// variable with a private setter, which strict concurrency rejects as shared mutable state).
    public static let manager = MTFontManager()
    
    let kDefaultFontSize = CGFloat(20)
    
    static var fontManager : MTFontManager {
        return manager
    }

    public init() { }

    // DOWNWRITE PATCH P6: one lock around the whole lookup (check, load, store, copy). The map was `@RWLocked`, whose reads
    // copied the wrapper (and so the dictionary) outside its lock, and the lookup was check-then-load-then-store: threads typesetting
    // at once from a cold cache copied the dictionary while another replaced it and released fonts they did not own (a crash on open).
    private let fontLock = NSLock()
    private var fonts = [String: MTFont]()

    /// The loaded fonts by name (tests empty it to start from a cold cache).
    var nameToFontMap: [String: MTFont] {
        get { fontLock.lock(); defer { fontLock.unlock() }; return fonts }
        set { fontLock.lock(); defer { fontLock.unlock() }; fonts = newValue }
    }

    public func font(withName name:String, size:CGFloat) -> MTFont? {
        fontLock.lock()
        defer { fontLock.unlock() }
        var f = fonts[name]
        if f == nil {
            // DOWNWRITE PATCH P1: a font that cannot be loaded is nil (and not cached), not a crash.
            guard let loaded = MTFont(fontWithName: name, size: size) else { return nil }
            f = loaded
            fonts[name] = loaded
        }
        
        if f!.fontSize == size { return f }
        else { return f!.copy(withSize: size) }
    }
    
    public func latinModernFont(withSize size:CGFloat) -> MTFont? {
        MTFontManager.fontManager.font(withName: "latinmodern-math", size: size)
    }
    
    // DOWNWRITE PATCH P4: the accessors for the eleven fonts that are not vendored were removed.

    public var defaultFont: MTFont? {
        MTFontManager.fontManager.latinModernFont(withSize: kDefaultFontSize)
    }


}
