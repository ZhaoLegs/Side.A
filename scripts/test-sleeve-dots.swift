// Run with swift scripts/test-sleeve-dots.swift on macOS.
import CoreText
import Foundation

let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Side.A/Side.A")
let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")),
                                                        format: nil) as! [String: Any]
let files = plist["UIAppFonts"] as! [String]
let latin = "SideADotsLatin-Bold"
for name in [latin, "SideADotsKana-Regular", "SideADotsHangul-Regular", "SideADotsHan-Regular"] {
    let file = files.first { $0.hasPrefix("SideAFonts/\(name).") }!
    let url = app.appendingPathComponent("Resources").appendingPathComponent(file)
    precondition(CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil))
    let face = CTFontCreateWithName(name as CFString, 34, nil)
    precondition(CTFontCopyPostScriptName(face) as String == name)
}

func shape(_ text: String, in font: CTFont) -> [CGGlyph] {
    let key = NSAttributedString.Key(rawValue: kCTFontAttributeName as String)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [key: font]))
    var glyphs: [CGGlyph] = []
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let face = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
        precondition(CTFontCopyPostScriptName(face) as String == latin, "Font fallback in \(text)")
        var part = Array(repeating: CGGlyph(0), count: CTRunGetGlyphCount(run))
        CTRunGetGlyphs(run, CFRange(), &part)
        glyphs += part
    }
    precondition(!glyphs.isEmpty && !glyphs.contains(0), "Missing glyph in \(text)")
    return glyphs
}

let codes = Array(0xC0...0x24F) + Array(0x1E00...0x1EFF)
for size: CGFloat in [22, 34] {
    let font = CTFontCreateWithName(latin as CFString, size, nil)
    for code in codes {
        let letter = String(Unicode.Scalar(code)!)
        let parts = letter.decomposedStringWithCanonicalMapping
        guard parts.unicodeScalars.count > 1, parts.unicodeScalars.first!.isASCII else { continue }
        let glyphs = shape(letter, in: font)
        precondition(glyphs.count == 1 && glyphs == shape(parts, in: font), "Mismatched accent on \(letter)")
    }
    let sample = "Beyoncé Zoë Niño déjà-vu Björk Ångström São Paulo Ça va Việt ǚ ǜ Phở Łódź Œuvre"
    for text in [sample, sample.uppercased(), sample.lowercased()] {
        precondition(shape(text, in: font) == shape(text.decomposedStringWithCanonicalMapping, in: font))
    }
}
print("PASS: registered dot fonts and composed/decomposed Latin in lyrics and titles")
