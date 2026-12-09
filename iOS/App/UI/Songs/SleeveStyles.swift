import CoreGraphics
import Foundation
import SwiftUI

/// A trait of a real record sleeve that the riffle draws on a cover: a crease, ring wear, a peeled price sticker. Each
/// one is drawn at a single strength and lands in a different place on each album, so that two sleeves with the same
/// style still differ.
enum SleeveStyle: String, CaseIterable, Sendable {
    case crease, wrinkles, shrink, dogear, ringwear, matte, linen, gloss, bow, cockle, bevel, sticker, sunfade, fingerprint,
         shelfwear, offset, pencil

    /// How worn the style is drawn, from 0 (clean) to 1 (clearly worn, never wrecked).
    var strength: Double {
        switch self {
        case .bevel: 0.7
        case .bow: 0.5
        case .cockle: 0.75
        case .crease: 0.5
        case .dogear: 0.35
        case .fingerprint: 0.75
        case .gloss: 0.5
        case .linen: 0.75
        case .matte: 0.35
        case .offset: 0.6
        case .pencil: 1
        case .ringwear: 0.6
        case .shelfwear: 1
        case .shrink: 0.5
        case .sticker: 0.7
        case .sunfade: 0.55
        case .wrinkles: 0.25
        }
    }

    /// The card stock that a sleeve is printed on. Every sleeve gets one of these, under its other styles.
    var stock: Bool { self == .matte || self == .linen || self == .cockle }

    /// A change that reads at a glance on a sleeve. The others are subtle, like the print or a coating, and are only
    /// ever drawn next to a large change. The dogear and the wrinkles count as subtle: at their strengths they barely
    /// show at the size of a phone, and a sleeve with only one of them would look clean.
    var large: Bool {
        switch self {
        case .matte, .linen, .cockle, .gloss, .bevel, .offset, .dogear, .wrinkles: false
        default: true
        }
    }

    static let stocks = allCases.filter(\.stock)
    static let largeOnes = allCases.filter(\.large)
    static let subtleOnes = allCases.filter { !$0.large && !$0.stock }

    /// The order the styles are drawn in: the print and the card first, then marks on the card, then the coatings over it.
    static let drawingOrder: [SleeveStyle] = [.sunfade, .offset, .matte, .linen, .cockle, .bow, .ringwear, .crease, .wrinkles,
                                              .sticker, .pencil, .shelfwear, .fingerprint, .gloss, .bevel, .shrink, .dogear]

    /// With mocks, `--sleeve-style=crease` draws one style on every sleeve, `--sleeve-style=crease,linen` a pair, and
    /// `--sleeve-style=none` leaves every sleeve clean.
    static let forced: [SleeveStyle]? = {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--mock"), let flag = args.first(where: { $0.hasPrefix("--sleeve-style=") }) else { return nil }
        return flag.dropFirst(15).split(separator: ",").compactMap { SleeveStyle(rawValue: String($0)) }
    }()
}

/// The styles of one album's sleeve, and the album that seeds where each of them lands.
struct SleeveWear: Hashable, Sendable {
    let album: String
    /// In drawing order.
    let styles: [SleeveStyle]

    /// The share of sleeves that get a subtle style next to their large change.
    static let pairShare = 0.7

    init(album: String, styles: [SleeveStyle]) {
        self.album = album
        self.styles = SleeveStyle.drawingOrder.filter(styles.contains)
    }

    /// The sleeve of an album, the same on every launch and in every view of the riffle.
    static func of(album id: String) -> SleeveWear {
        SleeveWear(album: id, styles: SleeveStyle.forced ?? pick(album: id))
    }

    /// Every sleeve is printed on one card stock and gets one large change on it, and seven in ten also get a subtle
    /// style. Two stocks, two large changes or two subtle styles never go together.
    static func pick(album id: String) -> [SleeveStyle] {
        let r = SleeveDice(SleeveDice.hash("wear", id))
        func one(_ styles: [SleeveStyle]) -> SleeveStyle { styles[min(Int(r.next() * Double(styles.count)), styles.count - 1)] }
        let stock = one(SleeveStyle.stocks), large = one(SleeveStyle.largeOnes)
        guard r.next() < pairShare else { return [stock, large] }
        return [stock, large, one(SleeveStyle.subtleOnes)]
    }

    /// Names the drawn cover in the cache, so a cover drawn with other styles is never shown for this one.
    var id: String { album + "|" + styles.map(\.rawValue).joined(separator: "+") }

    /// The numbers that place one style on this sleeve.
    func dice(_ style: SleeveStyle) -> SleeveDice { SleeveDice(SleeveDice.hash(style.rawValue, album)) }

    /// The shrink wrap's sheen, which moves with the sleeve's tilt instead of being drawn into the cover.
    var sheen: SleeveSheenShape? { styles.contains(.shrink) ? SleeveSheenShape(album: album) : nil }
}

/// Numbers from 0 to 1 that always come in the same order for the same seed (mulberry32), seeded with an FNV-1a hash.
final class SleeveDice {
    private var a: UInt32

    init(_ seed: UInt32) { a = seed }

    func next() -> Double {
        a = a &+ 0x6D2B_79F5
        var t = (a ^ (a >> 15)) &* (1 | a)
        t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
        return Double(t ^ (t >> 14)) / 4_294_967_296
    }

    func callAsFunction() -> CGFloat { CGFloat(next()) }

    static func hash(_ parts: String...) -> UInt32 {
        var h: UInt32 = 2_166_136_261
        for part in parts {
            for unit in part.utf16 {
                h ^= UInt32(unit)
                h = h &* 16_777_619
            }
            h ^= 0x9E37
            h = h &* 16_777_619
        }
        return h
    }
}

/// Where the shrink wrap's sheen crosses a sleeve, in shares of its side: a long diagonal band, crisp on its leading
/// side, with a few streaks of light across the plastic.
struct SleeveSheenShape: Hashable, Sendable {
    /// The direction across the band, in radians.
    let angle: Double
    /// Where the band starts and how wide it is, along that direction, from the top left corner.
    let start: Double
    let width: Double
    let alpha: Double
    let streaks: [Streak]

    struct Streak: Hashable, Sendable {
        let at: Double
        let alpha: Double
        let width: Double
    }

    init(album: String) {
        let r = SleeveDice(SleeveDice.hash("shrink-sheen", album))
        let k = SleeveStyle.shrink.strength
        let angle = (r.next() < 0.5 ? 1.0 : -1.0) * (0.5 + r.next() * 0.5)
        let nx = cos(angle), ny = sin(angle)
        let along = [0.0, nx, ny, nx + ny]
        let lo = along.min() ?? 0, hi = along.max() ?? 1
        let pos = lo + (0.22 + r.next() * 0.5) * (hi - lo)
        let width = 0.1 + r.next() * 0.14
        self.angle = angle
        self.width = width * 1.05
        start = pos - width * 0.05
        alpha = 0.1 + 0.2 * k
        streaks = (0 ..< 2 + Int(r.next() * 3)).map { _ in
            let at = pos + (r.next() - 0.3) * 0.35
            let alpha = (0.04 + 0.12 * k) * (0.4 + r.next() * 0.6)
            return Streak(at: at, alpha: alpha, width: 0.0015 + r.next() * 0.003)
        }
    }
}

/// The shrink wrap's sheen over a sleeve of the riffle. It slides along the flow as the sleeve tilts toward the stacks,
/// as a reflection on the plastic would, while the rest of the style stays drawn in the cover. A sleeve without a cover
/// gets no styles, so it gets no sheen either.
struct SleeveSheen: View {
    let song: Song?
    let shape: SleeveSheenShape
    let side: CGFloat
    let radius: CGFloat
    /// How far the sleeve stands from the front one, in albums, which sets its tilt.
    let offset: Double
    let vertical: Bool
    @Environment(AppModel.self) private var model
    @State private var covered = false

    var body: some View {
        if covered || song.map({ model.artwork.cachedThumbnail($0) != nil }) == true {
            sheen
        } else {
            Color.clear
                .allowsHitTesting(false)
                .task(id: song?.albumID) {
                    guard let song else { return }
                    covered = await model.artwork.thumbnail(for: song) != nil
                }
        }
    }

    private var sheen: some View {
        let tilt = min(max(offset, -1), 1)
        let slide = -tilt * 0.5 * side
        let n = CGPoint(x: cos(shape.angle), y: sin(shape.angle))
        return ZStack {
            band(at: shape.start + shape.width / 2, width: shape.width * side, n: n) {
                LinearGradient(stops: [.init(color: .white.opacity(0), location: 0), .init(color: .white.opacity(shape.alpha), location: 0.05),
                                       .init(color: .white.opacity(shape.alpha * 0.4), location: 0.4), .init(color: .white.opacity(0), location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            ForEach(Array(shape.streaks.enumerated()), id: \.offset) { _, streak in
                band(at: streak.at, width: max(0.5, streak.width * side), n: n) { Color.white.opacity(streak.alpha) }
            }
        }
        .frame(width: side, height: side)
        .offset(x: vertical ? 0 : slide, y: vertical ? slide : 0)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .allowsHitTesting(false)
    }

    /// A band across the whole sleeve, perpendicular to `n`, centred `at` that share of the side along it.
    private func band(at: Double, width: CGFloat, n: CGPoint, @ViewBuilder fill: () -> some View) -> some View {
        let half = Double(side) / 2
        let along = at * Double(side) - (half * n.x + half * n.y)
        return fill()
            .frame(width: width, height: side * 3)
            .rotationEffect(.radians(shape.angle))
            .position(x: half + n.x * along, y: half + n.y * along)
    }
}
