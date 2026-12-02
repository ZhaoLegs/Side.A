import SwiftUI
import UIKit
import WidgetKit

/// A closed jewel case using the historical 142×125 mm proportions and booklet inset.
/// The full `JewelCaseArt` bitmap pipeline stays in the app; this is a Widget-safe cousin.
struct WidgetJewelCase: View {
    var cover: UIImage?
    var title: String
    var isFront: Bool

    private var bookletLeft: CGFloat { SearchArtistPileLayout.caseWidth - 5 - 120 }
    private var plastic: Color { Color(red: 0xb9 / 255, green: 0xbc / 255, blue: 0xc0 / 255) }
    private func caseScale(_ size: CGSize) -> CGFloat {
        min(size.width / (SearchArtistPileLayout.caseWidth + 2 * SearchArtistPileLayout.shadowPad),
            size.height / (SearchArtistPileLayout.caseHeight + 2 * SearchArtistPileLayout.shadowPad))
    }

    @ViewBuilder private func artwork(_ cover: UIImage) -> some View {
        // Apple explicitly reserves fullColor for media artwork in accented mode.
        if #available(iOS 18.0, macOS 15.0, *) {
            Image(uiImage: cover).resizable().widgetAccentedRenderingMode(.fullColor)
        } else {
            Image(uiImage: cover).resizable()
        }
    }

    var body: some View {
        Canvas { context, size in
            let k = caseScale(size)
            let caseRect = CGRect(x: (size.width - SearchArtistPileLayout.caseWidth * k) / 2,
                                  y: (size.height - SearchArtistPileLayout.caseHeight * k) / 2,
                                  width: SearchArtistPileLayout.caseWidth * k,
                                  height: SearchArtistPileLayout.caseHeight * k)
            let radius = caseRect.width * 0.012
            // Short, subdued contact shadow: the CD is a magnet flush against the metal door.
            let shadow = Path(roundedRect: caseRect.insetBy(dx: -0.5 * k, dy: -0.5 * k), cornerRadius: radius + k)
            context.concatenate(CGAffineTransform(translationX: 0.25 * k, y: 0.55 * k))
            context.fill(shadow, with: .color(.black.opacity(isFront ? 0.14 : 0.10)))
            context.concatenate(CGAffineTransform(translationX: -0.25 * k, y: -0.55 * k))

            let body = Path(roundedRect: caseRect, cornerRadius: radius)
            context.fill(body, with: .color(plastic.opacity(0.28)))

            let hinge = CGRect(x: caseRect.minX, y: caseRect.minY, width: 14 * k, height: caseRect.height)
            context.fill(Path(roundedRect: hinge, cornerRadius: radius), with: .color(plastic.opacity(0.55)))
            for i in 0..<8 {
                let y = caseRect.minY + (16 + CGFloat(i) * 12) * k
                guard y < caseRect.maxY - 10 * k else { break }
                var rib = Path()
                rib.addRoundedRect(in: CGRect(x: caseRect.minX + 3 * k, y: y, width: 8 * k, height: 1.2 * k), cornerSize: CGSize(width: 0.6 * k, height: 0.6 * k))
                context.fill(rib, with: .color(.white.opacity(0.22)))
            }

            let booklet = CGRect(x: caseRect.minX + bookletLeft * k,
                                 y: caseRect.minY + (SearchArtistPileLayout.caseHeight - 120) / 2 * k,
                                 width: 120 * k, height: 120 * k)
            context.fill(Path(roundedRect: booklet, cornerRadius: 1.2 * k), with: .color(.gray.opacity(0.16)))

            // Clear lid + faint edge and sheen band over the booklet.
            context.stroke(body, with: .color(.white.opacity(0.35)), lineWidth: 0.8 * k)
            context.stroke(body, with: .color(.black.opacity(0.18)), lineWidth: 0.4 * k)
            let sheen = CGRect(x: caseRect.minX, y: caseRect.minY + caseRect.height * 0.41,
                               width: caseRect.width, height: caseRect.height * 0.28)
            context.fill(Path(sheen), with: .linearGradient(
                Gradient(colors: [Color.white.opacity(0), Color.white.opacity(0.16), Color.white.opacity(0)]),
                startPoint: CGPoint(x: sheen.minX, y: sheen.minY),
                endPoint: CGPoint(x: sheen.maxX, y: sheen.maxY)
            ))
        }
        .overlay {
            if let cover {
                GeometryReader { geo in
                    let k = caseScale(geo.size)
                    let x = (geo.size.width - SearchArtistPileLayout.caseWidth * k) / 2 + bookletLeft * k
                    let y = (geo.size.height - SearchArtistPileLayout.caseHeight * k) / 2 + 2.5 * k
                    artwork(cover)
                        .scaledToFill()
                        .frame(width: 120 * k, height: 120 * k)
                        .clipped()
                        .overlay {
                            LinearGradient(colors: [.clear, .white.opacity(0.12), .clear],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                        }
                        .position(x: x + 60 * k, y: y + 60 * k)
                }
            }
        }
        .aspectRatio(SearchArtistPileLayout.caseWidth / SearchArtistPileLayout.caseHeight, contentMode: .fit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
