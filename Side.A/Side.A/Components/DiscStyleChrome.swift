import SwiftUI
import UIKit

// MARK: - Jewel case shell colour (clear / ice-blue frosted)

enum JewelCaseColor: String, CaseIterable, Identifiable {
    case clear, iceBlue
    static let key = "vinyl.jewelCaseColor"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .clear: return L("透明")
        case .iceBlue: return L("冰蓝")
        }
    }
}

extension View {
    /// Tints clear acrylic case art toward the selected shell colour without rebuilding bitmaps.
    func jewelCaseShellTint(_ color: JewelCaseColor) -> some View {
        modifier(JewelCaseShellTint(color: color))
    }
}

// MARK: - Clear-ring CD (transparent outer acrylic + mini silver core + curved lettering)

extension EnvironmentValues {
    /// t1928u: album lettering for the clear-ring disc, so every place that draws it prints the same arcs.
    @Entry var discLettering: DiscLettering = .init()
}

struct DiscLettering: Equatable {
    var title: String = ""
    var artist: String = ""
    var year: String = ""
    var tracks: CaseTrackPage? = nil
}

/// Transparent outer ring CD: glass edge, reduced silver data area, curved white lettering.
struct ClearRingDisc: View {
    var size: CGFloat
    var lettering: DiscLettering = .init()
    var spinClock: DiscSpinClock? = nil
    var angle: Angle = .zero
    var mirrored = false

    @Environment(\.discLettering) private var envLettering

    var body: some View {
        let resolved = lettering == DiscLettering() ? envLettering : lettering
        let face = Image(uiImage: Self.image(size: size, lettering: resolved)).resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
        Group {
            if let spinClock {
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: spinClock.paused)) { frame in
                    face.rotationEffect(.degrees(spinClock.angle(frame.date)))
                }
            } else {
                face.rotationEffect(angle)
            }
        }
        .scaleEffect(x: mirrored ? -1 : 1, y: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @MainActor
    static func image(size: CGFloat, lettering: DiscLettering) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.preferredRange = .standard
        format.scale = 3
        let side = max(8, size)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { renderer in
            let c = renderer.cgContext
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let R = side / 2
            let space = CGColorSpaceCreateDeviceRGB()
            func circle(_ f: CGFloat) -> CGRect {
                let r = R * f
                return CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
            }
            func rgb(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
                CGColor(red: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                        blue: CGFloat(hex & 255) / 255, alpha: a)
            }

            // Reference proportions: clear outer polycarbonate 0.60–1.0, silver diffractive data ring
            // 0.345–0.60, smoked clear clamping hub 0.10–0.345, transparent bore 0–0.10.
            let silverOuter: CGFloat = 0.60, silverInner: CGFloat = 0.345

            // --- Silver data ring: bright brushed silver with alternating cool-grey / white highlight fans
            // and pink-violet / cyan-blue / warm-gold diffraction.
            c.saveGState()
            c.addEllipse(in: circle(silverOuter))
            c.addEllipse(in: circle(silverInner))
            c.clip(using: .evenOdd)
            // Degrees clockwise from the right edge (y down): 90 = bottom, 180 = left, 270 = top.
            let fan: [(CGFloat, Int)] = [
                (0, 0xb9bcc2), (18, 0xd9dce0), (34, 0xa4a8b0), (50, 0x8e939c),
                (62, 0xb8bcc4), (74, 0xe6d7a8), (82, 0xf6c9d8), (90, 0xd9c6f0),
                (98, 0xbfe6f2), (106, 0xeaf6f8), (116, 0xffffff), (128, 0xf4f5f6),
                (142, 0xdfe2e6), (156, 0xffffff), (170, 0xfbfbfc), (184, 0xe9ebee),
                (198, 0xc6cad0), (212, 0xa1a6ae), (226, 0xbcc0c7), (240, 0xdcdfe3),
                (252, 0xf7f8f9), (262, 0xe2e6ea), (274, 0xc3c9d0), (286, 0xacd8e6),
                (296, 0xd6c4ea), (306, 0xf3d0c0), (316, 0xf7ecc8), (328, 0xfafafa),
                (342, 0xd2d5da), (360, 0xb9bcc2)
            ]
            let conic = CGGradient(colorsSpace: space, colors: fan.map { rgb($0.1) } as CFArray,
                                   locations: fan.map { $0.0 / 360 })
            if let conic { CGContextDrawConicGradient(c, conic, center, 0) }

            // Radial modelling: darker inner shoulder, bright body, crisp outer shoulder.
            let radial: [(CGFloat, CGFloat, CGFloat)] = [
                (silverInner, 0.10, 0.30), (0.37, 0.0, 0.10), (0.42, 1.0, 0.10),
                (0.50, 1.0, 0.16), (0.565, 1.0, 0.04), (0.585, 0.15, 0.10), (silverOuter, 0.05, 0.28)
            ]
            if let g = CGGradient(colorsSpace: space, colors: radial.map { CGColor(gray: $0.1, alpha: $0.2) } as CFArray,
                                  locations: radial.map { $0.0 }) {
                c.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: R, options: [])
            }
            // Fine concentric groove texture of the data area.
            var gr: CGFloat = silverInner + 0.012
            var gi = 0
            while gr < silverOuter - 0.008 {
                c.setLineWidth(max(0.3, R * 0.0016))
                c.setStrokeColor(CGColor(gray: gi % 2 == 0 ? 1 : 0.35, alpha: 0.10))
                c.strokeEllipse(in: circle(gr))
                gr += 0.009; gi += 1
            }
            c.restoreGState()

            // Physical cut edges where the silver foil meets the clear plastic.
            c.setStrokeColor(UIColor(white: 0.08, alpha: 0.55).cgColor)
            c.setLineWidth(max(0.6, R * 0.006))
            c.strokeEllipse(in: circle(silverOuter + 0.004))
            c.setStrokeColor(UIColor(white: 1, alpha: 0.85).cgColor)
            c.setLineWidth(max(0.5, R * 0.004))
            c.strokeEllipse(in: circle(silverOuter - 0.004))
            c.setStrokeColor(UIColor(white: 0.04, alpha: 0.70).cgColor)
            c.setLineWidth(max(0.6, R * 0.007))
            c.strokeEllipse(in: circle(silverInner - 0.004))
            c.setStrokeColor(UIColor(white: 1, alpha: 0.55).cgColor)
            c.setLineWidth(max(0.4, R * 0.003))
            c.strokeEllipse(in: circle(silverInner + 0.006))

            // --- Clamping hub: smoked transparent glass that mutes the tray teeth behind it.
            c.saveGState()
            c.addEllipse(in: circle(silverInner - 0.006))
            c.addEllipse(in: circle(0.10))
            c.clip(using: .evenOdd)
            UIColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 0.46).setFill()
            c.fillEllipse(in: circle(silverInner))
            // faint glass sheen across the hub
            if let sheen = CGGradient(colorsSpace: space,
                                      colors: [CGColor(gray: 1, alpha: 0.0), CGColor(gray: 1, alpha: 0.12), CGColor(gray: 1, alpha: 0.0)] as CFArray,
                                      locations: [0.0, 0.5, 1.0]) {
                c.drawLinearGradient(sheen, start: CGPoint(x: center.x - R * 0.3, y: center.y - R * 0.3),
                                     end: CGPoint(x: center.x + R * 0.3, y: center.y + R * 0.3), options: [])
            }
            c.restoreGState()

            // Dark stacking ring and two fine moulded clamping ridges.
            c.setStrokeColor(UIColor(white: 0.0, alpha: 0.55).cgColor)
            c.setLineWidth(max(1, R * 0.022))
            c.strokeEllipse(in: circle(0.318))
            c.setStrokeColor(UIColor(white: 1, alpha: 0.20).cgColor)
            c.setLineWidth(max(0.4, R * 0.003))
            c.strokeEllipse(in: circle(0.331))
            for (r, a): (CGFloat, CGFloat) in [(0.232, 0.55), (0.170, 0.45)] {
                c.setStrokeColor(UIColor(white: 0, alpha: 0.45).cgColor)
                c.setLineWidth(max(0.5, R * 0.004))
                c.strokeEllipse(in: circle(r - 0.004))
                c.setStrokeColor(UIColor(white: 1, alpha: a).cgColor)
                c.setLineWidth(max(0.5, R * 0.0045))
                c.strokeEllipse(in: circle(r))
            }

            // Industrial matrix micro-code: barcode-like radial ticks around the hub, clearest on the right.
            c.saveGState()
            var seed: UInt32 = 0x5A1D
            func rnd() -> CGFloat { seed = seed &* 1664525 &+ 1013904223; return CGFloat(seed >> 8) / CGFloat(1 << 24) }
            let tickMid = R * 0.292, tickHalf = R * 0.017
            var a0 = -CGFloat.pi * 0.42
            var group = 0
            while a0 < CGFloat.pi * 0.40 {
                let long = rnd() > 0.3
                let alpha: CGFloat = (long ? 0.92 : 0.6)
                c.setStrokeColor(UIColor(white: 0.95, alpha: alpha).cgColor)
                c.setLineWidth(max(0.6, R * (0.004 + rnd() * 0.006)))
                let half = tickHalf * (long ? 1 : 0.6)
                c.move(to: CGPoint(x: center.x + (tickMid - half) * cos(a0), y: center.y + (tickMid - half) * sin(a0)))
                c.addLine(to: CGPoint(x: center.x + (tickMid + half) * cos(a0), y: center.y + (tickMid + half) * sin(a0)))
                c.strokePath()
                a0 += 0.016 + rnd() * 0.014
                group += 1
                if group % 7 == 0 { a0 += 0.02 }
            }
            // A short run of micro-code on the lower-left too, like pressed discs.
            var a1 = CGFloat.pi * 0.70
            while a1 < CGFloat.pi * 0.98 {
                c.setStrokeColor(UIColor(white: 0.95, alpha: 0.7).cgColor)
                c.setLineWidth(max(0.5, R * 0.004))
                c.move(to: CGPoint(x: center.x + (tickMid - tickHalf * 0.7) * cos(a1), y: center.y + (tickMid - tickHalf * 0.7) * sin(a1)))
                c.addLine(to: CGPoint(x: center.x + (tickMid + tickHalf * 0.7) * cos(a1), y: center.y + (tickMid + tickHalf * 0.7) * sin(a1)))
                c.strokePath()
                a1 += 0.02 + rnd() * 0.012
            }
            c.restoreGState()

            // Bore: smoked dark transparent.
            c.setBlendMode(.clear)
            c.fillEllipse(in: circle(0.10))
            c.setBlendMode(.normal)
            UIColor(red: 0.03, green: 0.03, blue: 0.04, alpha: 0.50).setFill()
            c.fillEllipse(in: circle(0.10))
            c.setStrokeColor(UIColor(white: 1, alpha: 0.60).cgColor)
            c.setLineWidth(max(0.5, R * 0.005))
            c.strokeEllipse(in: circle(0.101))

            // --- Clear outer acrylic: no fill, only a fine cut-edge refraction and a faint inner return.
            c.setStrokeColor(UIColor(white: 1, alpha: 0.72).cgColor)
            c.setLineWidth(max(0.8, R * 0.006))
            c.strokeEllipse(in: circle(0.996))
            c.setStrokeColor(UIColor(white: 1, alpha: 0.24).cgColor)
            c.setLineWidth(max(0.5, R * 0.004))
            c.strokeEllipse(in: circle(0.984))
            c.setStrokeColor(UIColor(white: 0, alpha: 0.16).cgColor)
            c.setLineWidth(max(0.5, R * 0.003))
            c.strokeEllipse(in: circle(0.974))

            Self.drawLettering(c, center: center, radius: R, lettering: lettering)
        }
    }

    private static func serif(_ size: CGFloat, bold: Bool = false) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .medium)
        if let d = base.fontDescriptor.withDesign(.serif) { return UIFont(descriptor: d, size: size) }
        return UIFont(name: bold ? "TimesNewRomanPS-BoldMT" : "TimesNewRomanPSMT", size: size) ?? base
    }

    /// [03:18]-style length.
    private static func padded(_ t: String) -> String {
        let parts = t.split(separator: ":")
        guard parts.count == 2, let m = Int(parts[0]) else { return t }
        return String(format: "%02d:%@", m, String(parts[1]))
    }

    /// Reference layout — large white serif silk-screen arcs.
    /// Upper-left: one concentric arc per track, outermost first, stepping inward across the silver ring.
    /// Lower-left outer ring: album title, largest. Upper-right outer: "SIDE.A, artist, year"; inside it "All rights reserved".
    private static func drawLettering(_ c: CGContext, center: CGPoint, radius: CGFloat, lettering: DiscLettering) {
        let white = UIColor.white
        let shadow = NSShadow()
        shadow.shadowColor = UIColor.black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = max(0.8, radius * 0.010)
        shadow.shadowOffset = CGSize(width: 0, height: max(0.3, radius * 0.003))

        let tracks = lettering.tracks?.lines ?? []
        let maxTracks = min(6, tracks.count)
        if maxTracks > 0 {
            let size: CGFloat = maxTracks > 4 ? 0.092 : (maxTracks > 2 ? 0.108 : 0.122)
            let font = serif(max(8, radius * size))
            let step: CGFloat = size * 1.12
            for i in 0..<maxTracks {
                let line = tracks[i]
                var label = "\(line.id + 1). \(line.title)"
                if let d = line.durationText { label += " [\(padded(d))]" }
                let ring = radius * (0.905 - CGFloat(i) * step)
                drawArced(c, text: label, center: center, radius: ring, midAngle: .pi * 1.19,
                          font: font, color: white, clockwise: true, shadow: shadow)
            }
        }

        let title = lettering.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            let font = serif(max(10, radius * 0.19), bold: true)
            drawArced(c, text: title, center: center, radius: radius * 0.80, midAngle: .pi * 0.67,
                      font: font, color: white, clockwise: false, shadow: shadow)
        }

        var creditParts: [String] = ["SIDE.A"]
        let artist = lettering.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if !artist.isEmpty { creditParts.append(artist) }
        if !lettering.year.isEmpty { creditParts.append(lettering.year) }
        let creditFont = serif(max(7, radius * 0.098))
        drawArced(c, text: creditParts.joined(separator: ", "), center: center, radius: radius * 0.905,
                  midAngle: -.pi * 0.27, font: creditFont, color: white,
                  clockwise: true, shadow: shadow)
        drawArced(c, text: "All rights reserved", center: center, radius: radius * 0.79,
                  midAngle: -.pi * 0.22, font: creditFont, color: white.withAlphaComponent(0.97),
                  clockwise: true, shadow: shadow)
    }

    private static func drawArced(_ c: CGContext, text: String, center: CGPoint, radius: CGFloat,
                                  midAngle: CGFloat, font: UIFont, color: UIColor, clockwise: Bool, shadow: NSShadow? = nil) {
        guard !text.isEmpty else { return }
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .strokeColor: UIColor.black.withAlphaComponent(0.38),
            .strokeWidth: -1.6
        ]
        if let shadow { attrs[.shadow] = shadow }
        let attributed = NSAttributedString(string: text, attributes: attrs)
        let total = attributed.size().width
        guard total > 1 else { return }
        let dir: CGFloat = clockwise ? 1 : -1
        let span = min(CGFloat.pi * 1.1, total / max(radius, 1))
        var angle = midAngle - dir * span / 2
        c.saveGState()
        for i in 0..<attributed.length {
            let ch = attributed.attributedSubstring(from: NSRange(location: i, length: 1))
            let w = ch.size().width
            let glyphAngle = angle + dir * (w / 2) / max(radius, 1)
            let x = center.x + radius * cos(glyphAngle)
            let y = center.y + radius * sin(glyphAngle)
            c.saveGState()
            c.translateBy(x: x, y: y)
            c.rotate(by: glyphAngle + (clockwise ? .pi / 2 : -.pi / 2))
            let s = ch.size()
            ch.draw(at: CGPoint(x: -s.width / 2, y: -s.height / 2))
            c.restoreGState()
            angle += dir * w / max(radius, 1)
        }
        c.restoreGState()
    }

}


/// Ice-blue frosted shell: a saturated glacial multiply plus a translucent blue body laid only over the
/// plastic's own pixels (source-at-top), with a soft satin sheen. Clear leaves the art untouched.
private struct JewelCaseShellTint: ViewModifier {
    let color: JewelCaseColor
    func body(content: Content) -> some View {
        // t1934u: the blue shell was removed; the tint never changes the clear art.
        content
    }
}
