import SwiftUI
import UIKit

/// Theme's honey colours as SwiftUI colours. The overloads take either a UIColor or a Color, so these keep
/// compiling whichever one Theme declares.
enum SongsPalette {
    static func color(_ color: UIColor) -> Color { Color(uiColor: color) }
    static func color(_ color: Color) -> Color { color }

    static let honey = color(Theme.honey)
    static let honeyInk = color(Theme.honeyInk)
    /// The web remote's green status dot.
    static let connected = Color(Theme.oklch(0.72, 0.17, 150))
}

/// A song's cover: the album art, or the web remote's empty cover (a soft fill with a note) when there is none. With
/// `wear`, the riffle's sleeves show the cover with the styles of their sleeve drawn in.
struct SongsCover: View {
    let song: Song?
    var size: CGFloat = 44
    var radius: CGFloat = 10
    var wear: SleeveWear?
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?

    /// The cover in memory already: the worn one, or until it is drawn, the plain one.
    private var cached: UIImage? {
        guard let song else { return nil }
        return wear.flatMap { model.artwork.cachedWorn(song, wear: $0) } ?? model.artwork.cachedThumbnail(song)
    }

    var body: some View {
        ZStack {
            if let image = image ?? cached {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Theme.fill
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(Theme.muted.opacity(0.55))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: radius, style: .continuous))
        .task(id: model.coverRequest(song) + (wear.map { "|" + $0.id } ?? "")) {
            guard let song else { return }
            if let wear {
                image = await model.artwork.wornThumbnail(for: song, wear: wear)
            } else {
                image = await model.artwork.thumbnail(for: song)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A small record with the cover as its label, drawn like the web remote's `.record`: grooves on vinyl, a ring
/// around the label, the spindle and a fixed sheen. It spins while its song plays.
struct SongsRecord: View {
    let song: Song?
    var size: CGFloat = 72
    var spinning = false
    /// Off for the record of the sleeve flow, which moves on every frame of a riffle.
    var shadow = true
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The player covers the songs face: the record stops turning until it shows again.
    @Environment(\.pageCovered) private var covered
    @State private var image: UIImage?

    var body: some View {
        let turning = spinning && !reduceMotion
        ZStack {
            // Only the angle changes on each frame. The disc is a view of its own with the same size and image, so
            // SwiftUI doesn't draw its grooves again for every new angle.
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !turning || covered)) { context in
                SongsDisc(size: size, image: image)
                    .rotationEffect(.degrees(turning ? angle(at: context.date) : 0))
            }
            AngularGradient(stops: [
                .init(color: .clear, location: 0), .init(color: .clear, location: 0.06),
                .init(color: .white.opacity(0.13), location: 0.12), .init(color: .clear, location: 0.2),
                .init(color: .clear, location: 0.5), .init(color: .white.opacity(0.1), location: 0.62),
                .init(color: .clear, location: 0.7), .init(color: .clear, location: 1),
            ], center: .center, angle: .degrees(-50))
                .clipShape(Circle())
                .allowsHitTesting(false)
        }
        .frame(width: size, height: size)
        .modifier(SongsShadow(on: shadow, radius: size * 0.06, y: size * 0.04, composite: false))
        .task(id: model.coverRequest(song)) {
            guard let song else { return }
            image = model.artwork.cachedThumbnail(song)
            if image == nil { image = await model.artwork.thumbnail(for: song) }
        }
        .accessibilityHidden(true)
    }

    /// One turn every 7 seconds, as the web remote's spin.
    private func angle(at date: Date) -> Double {
        date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 7) / 7 * 360
    }
}

/// The small record's vinyl, grooves and label, drawn like the web remote's `.record`.
private struct SongsDisc: View, Equatable {
    let size: CGFloat
    let image: UIImage?

    var body: some View {
        ZStack {
            Canvas { context, canvas in
                let r = canvas.width / 2
                let center = CGPoint(x: r, y: r)
                func circle(_ radius: CGFloat) -> Path {
                    Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                }
                context.fill(circle(r), with: .color(Theme.vinyl))
                var groove = r * 0.58
                while groove < r - 1 {
                    context.stroke(circle(groove), with: .color(Theme.groove), lineWidth: 0.8)
                    groove += 2.4
                }
                context.stroke(circle(r * 0.62), with: .color(.white.opacity(0.04)), lineWidth: 0.6)
                // The web remote's inset rim, a little stronger, because the vinyl is nearly as dark as the page in dark mode.
                context.stroke(circle(r - 0.75), with: .color(.white.opacity(0.1)), lineWidth: 1.5)
            }
            label
                .frame(width: size * 0.54, height: size * 0.54)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color(white: 0, opacity: 0.35), lineWidth: max(1.5, size * 0.02)))
            Circle()
                .fill(Theme.background)
                .frame(width: max(3, size * 0.045), height: max(3, size * 0.045))
                .shadow(color: Color(white: 0, opacity: 0.5), radius: 0.5, y: 0.5)
        }
    }

    @ViewBuilder private var label: some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            // A plain honey label, like the record in the Song title pictures, when the song has no cover.
            SongsPalette.honey
        }
    }

    static func == (a: SongsDisc, b: SongsDisc) -> Bool { a.size == b.size && a.image === b.image }
}

/// The key of a song, as the HUD writes it: the tonic, its sharp or flat faded, and a small m for minor.
struct SongsKeyName: View {
    let key: MusicKey

    var body: some View {
        let name = key.tonicName
        let tonic = String(name.prefix(1))
        let accidental = String(name.dropFirst())
        let minor = key.minor
        return Text("\(Text(verbatim: tonic))\(Text(verbatim: accidental).foregroundStyle(Theme.ink.opacity(0.45)))\(Text(verbatim: minor ? "m" : "").font(Theme.font(10, .semibold)).foregroundStyle(Theme.ink.opacity(0.72)))")
    }
}

/// The key pill of a song row: the key it plays in, with the saved shift in a honey chip, like the web remote's
/// `.pill .shift`.
struct SongsKeyPill: View {
    let key: MusicKey
    var shift = 0

    var body: some View {
        HStack(spacing: 4) {
            SongsKeyName(key: key.transposed(shift))
            if shift != 0 {
                Text(shift > 0 ? "+\(shift)" : "−\(-shift)")
                    .font(Theme.font(11, .bold))
                    .foregroundStyle(SongsPalette.honeyInk)
                    .padding(.horizontal, 5)
                    .frame(height: 17)
                    .background(SongsPalette.honey, in: .rect(cornerRadius: 8, style: .continuous))
            }
        }
        .font(Theme.font(13, .bold))
        .foregroundStyle(Theme.ink)
        .padding(.leading, 9)
        .padding(.trailing, shift != 0 ? 4 : 9)
        .frame(height: 24)
        .background(Theme.fill, in: .capsule)
        .fixedSize()
    }
}

/// A section label of the songs face, like the web remote's `.section > .label`.
struct SongsHeader<Trailing: View>: View {
    let text: String
    var trailing: () -> Trailing

    init(_ text: String, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.text = text
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(Theme.font(13, .semibold))
                .foregroundStyle(Theme.muted.opacity(0.8))
                .textCase(nil)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            trailing()
        }
        .frame(minHeight: 28)
    }
}

extension SongsHeader where Trailing == EmptyView {
    init(_ text: String) {
        self.text = text
        trailing = { EmptyView() }
    }
}

/// A small capsule button of the songs face (Retry, Download, Stop), tinted like the web remote's buttons.
struct SongsCapsuleButton: View {
    let title: String
    var systemImage: String?
    var tint: Color = Theme.fill
    var textColor: Color = Theme.ink
    var height: CGFloat = 30
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage { Image(systemName: systemImage).font(.system(size: height * 0.4, weight: .bold)) }
                Text(title).font(Theme.font(14, .bold))
            }
            .foregroundStyle(textColor)
            .opacity(isEnabled ? 1 : 0.45)
            .padding(.horizontal, 12)
            .frame(height: height)
            .background(tint, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// The ✕ beside a failed control, which puts it back as it was.
struct SongsDismissButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.muted)
                .frame(width: 30, height: 30)
                .background(Theme.fill, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss")
    }
}

/// Counts of five digits and more grouped by a narrow no-break space, as everywhere in Muskey.
func spacedCount(_ n: Int) -> String {
    let digits = String(n)
    guard n >= 10000 else { return digits }
    var out = ""
    for (i, c) in digits.reversed().enumerated() {
        if i > 0, i % 3 == 0 { out.append("\u{202F}") }
        out.append(c)
    }
    return String(out.reversed())
}
