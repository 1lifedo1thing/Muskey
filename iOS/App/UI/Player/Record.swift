import SwiftUI
import UIKit

/// The record inside the ring, with the cover as its label. It turns like a turntable while the song plays and keeps
/// its angle through a pause. Paused, the cover is dimmed and a little blurred under a white play glyph, and a finger
/// on the record dims and blurs it more.
///
/// A tap plays or pauses, a double tap starts the song over after a countdown, a long press turns Repeat song on or
/// off, a slide up or down turns the page to the songs, and a swipe left or right shows the lyrics.
struct RecordView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let ui: PlayerUI
    let size: CGFloat

    var body: some View {
        let player = model.player
        let place = model.settings.songTitle
        let onCover = place == .cover
        let label = size * (place == .grooves ? 0.44 : 0.54)
        let moving = (player.isPlaying && !reduceMotion) || ui.countdown != nil || ui.spin.backspinning(at: .now)
        TimelineView(.animation(paused: !moving)) { context in
            let angle = ui.spin.angle(at: context.date)
            let rewinding = ui.countdown != nil || ui.spin.backspinning(at: context.date)
            ZStack {
                if onCover, let cover = ui.cover {
                    CoverDisc(image: cover, size: size)
                        .rotationEffect(.degrees(angle))
                } else {
                    Vinyl(size: size)
                }
                if !onCover {
                    RecordLabel(image: ui.cover, size: label, state: labelState(rewinding: rewinding))
                        .rotationEffect(.degrees(angle))
                    Circle()
                        .fill(Color(white: 0.95).shadow(.inner(color: .black.opacity(0.5), radius: 1, y: 1)))
                        .frame(width: 9, height: 9)
                        .opacity(rewinding ? 0 : 1)
                }
                Sheen()
                if onCover {
                    CoverTitle(size: size)
                        .opacity(rewinding || ui.hot ? 0 : 1)
                }
                if place == .grooves {
                    GrooveTitle(size: size)
                }
                if let seconds = ui.countdown {
                    CountdownRing(seconds: seconds, diameter: onCover ? size * 0.6 : label * 1.12)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
                glyph(label: label, onCover: onCover, rewinding: rewinding)
                if player.repeatSong {
                    Image(systemName: "repeat.1")
                        .font(.system(size: size * 0.05, weight: .bold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: size * 0.105, height: size * 0.105)
                        .background(.black.opacity(0.5), in: .circle)
                        .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                        .offset(y: (onCover ? size * 0.3 : label / 2) - size * 0.07)
                        .transition(.scale.combined(with: .opacity))
                        .accessibilityHidden(true)
                }
            }
            .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
        .overlay {
            RecordTouch(
                tap: {
                    guard player.song != nil else { return }
                    player.togglePlay()
                    Haptics.tap()
                },
                doubleTap: {
                    guard player.song != nil else { return }
                    ui.fromTheStart(player)
                },
                longPress: {
                    guard player.song != nil else { return }
                    withAnimation(.snappy(duration: 0.25)) { player.repeatSong.toggle() }
                    Haptics.flip()
                },
                slide: { edge in
                    switch edge {
                    case .top: turnPage(.up)
                    case .bottom: turnPage(.down)
                    case .leading: ui.showDiscFace(.lyrics, of: model, finger: -1)
                    case .trailing: ui.showDiscFace(.lyrics, of: model, finger: 1)
                    }
                },
                hot: { down in
                    withAnimation(.easeOut(duration: 0.2)) { ui.hot = down }
                }
            )
        }
        .animation(.easeOut(duration: 0.2), value: player.isPlaying)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
        .accessibilityValue(ui.countdown.map { "\($0)" } ?? (player.repeatSong ? "Repeat song" : ""))
        .accessibilityIdentifier("record")
        .accessibilityAction { player.togglePlay() }
        .accessibilityAction(named: "From the start") { ui.fromTheStart(player) }
        .accessibilityAction(named: "Repeat song") { player.repeatSong.toggle() }
        .accessibilityAction(named: "Lyrics") { ui.showDiscFace(.lyrics, of: model) }
    }

    private func labelState(rewinding: Bool) -> RecordLabel.State {
        if rewinding || ui.hot { return .hot }
        return model.player.isPlaying ? .playing : .paused
    }

    /// The white play or pause glyph: it shows while paused and under a finger. On cover, the title sits where the
    /// glyph would, so the glyph shows only under a finger.
    @ViewBuilder
    private func glyph(label: CGFloat, onCover: Bool, rewinding: Bool) -> some View {
        let playing = model.player.isPlaying
        let shown = !rewinding && (ui.hot || (!playing && !onCover)) && model.player.song != nil
        Image(systemName: playing ? "pause.fill" : "play.fill")
            .font(.system(size: size * 0.54 * 0.36, weight: .bold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
            .offset(x: playing ? 0 : size * 0.54 * 0.36 * 0.07)
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(false)
    }
}

/// The black vinyl with its grooves, drawn once: the grooves are circles, so they look the same at any angle.
private struct Vinyl: View {
    let size: CGFloat

    var body: some View {
        Canvas { context, box in
            let center = CGPoint(x: box.width / 2, y: box.height / 2)
            let radius = box.width / 2
            context.fill(Path(ellipseIn: CGRect(origin: .zero, size: box)), with: .color(Theme.vinyl))
            var grooves = Path()
            var r: CGFloat = 2
            while r < radius - 0.4 {
                grooves.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                r += 2.4
            }
            context.stroke(grooves, with: .color(Theme.groove), lineWidth: 0.8)
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .overlay(Circle().strokeBorder(.white.opacity(0.04), lineWidth: 2))
        .shadow(color: Theme.shadow, radius: 14, y: 10)
    }
}

/// On cover: the cover over the whole disc, dimmed under fine grooves, which turns with the record.
private struct CoverDisc: View {
    let image: UIImage
    let size: CGFloat

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .overlay {
                Canvas { context, box in
                    let center = CGPoint(x: box.width / 2, y: box.height / 2)
                    var grooves = Path()
                    var r: CGFloat = 0.6
                    while r < box.width / 2 {
                        grooves.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                        r += 2.6
                    }
                    context.stroke(grooves, with: .color(.black.opacity(0.2)), lineWidth: 1.2)
                }
            }
            .overlay(Color(red: 12 / 255, green: 9 / 255, blue: 9 / 255).opacity(0.58))
            .clipShape(.circle)
            .shadow(color: Theme.shadow, radius: 14, y: 10)
    }
}

/// The cover as the record's label, dimmed while paused and more under a finger or while the song rewinds.
private struct RecordLabel: View {
    enum State { case playing, paused, hot }
    let image: UIImage?
    let size: CGFloat
    let state: State

    var body: some View {
        let dim: Double = switch state {
        case .playing: 1
        case .paused: 0.7
        case .hot: 0.5
        }
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Theme.groove
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.3, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.3))
            }
        }
        .frame(width: size, height: size)
        .colorMultiply(Color(white: dim))
        .blur(radius: state == .hot ? 3 : state == .paused ? 0.6 : 0)
        .scaleEffect(state == .hot ? 1.08 : state == .paused ? 1.04 : 1)
        .frame(width: size, height: size)
        .clipShape(.circle)
        .background(Circle().fill(.black.opacity(0.35)).padding(-3))
        .animation(.easeOut(duration: 0.2), value: state)
    }
}

/// A light that stays still over the turning record.
private struct Sheen: View {
    var body: some View {
        Circle()
            .fill(AngularGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .clear, location: 0.06),
                .init(color: .white.opacity(0.13), location: 0.12),
                .init(color: .clear, location: 0.2),
                .init(color: .clear, location: 0.5),
                .init(color: .white.opacity(0.1), location: 0.62),
                .init(color: .clear, location: 0.7),
                .init(color: .clear, location: 1),
            ], center: .center, startAngle: .degrees(-50), endAngle: .degrees(310)))
            .allowsHitTesting(false)
    }
}

/// On cover: the title and the artist over the dimmed cover.
private struct CoverTitle: View {
    @Environment(AppModel.self) private var model
    let size: CGFloat

    var body: some View {
        let song = model.player.song
        VStack(spacing: 3) {
            Text(song?.title ?? "Nothing playing")
                .font(Theme.font(min(22, size * 0.08), .heavy))
                .lineLimit(3)
                .multilineTextAlignment(.center)
            if let artist = song?.artist, !artist.isEmpty {
                Text(artist)
                    .font(Theme.font(min(16, size * 0.06), .semibold))
                    .lineLimit(1)
                    .opacity(0.8)
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.45), radius: 8, y: 1)
        .padding(.horizontal, size * 0.14)
        .frame(width: size, height: size)
        .allowsHitTesting(false)
    }
}

/// Grooves: the title along the top of the grooves and the artist along the bottom, as the web remote's text paths.
private struct GrooveTitle: View {
    @Environment(AppModel.self) private var model
    let size: CGFloat

    var body: some View {
        let song = model.player.song
        let fontSize = size * 0.074
        ZStack {
            ArcText(text: song?.title ?? "Nothing playing", radius: size * 0.355, size: fontSize, weight: .bold,
                    tracking: fontSize * 0.07, top: true, color: .white.opacity(0.92))
            if let artist = song?.artist, !artist.isEmpty {
                ArcText(text: artist, radius: size * 0.355, size: fontSize, weight: .semibold,
                        tracking: fontSize * 0.07, top: false, color: .white.opacity(0.62))
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
    }
}

/// Text laid along an arc of a circle, upright at the top or the bottom, cut with an ellipsis where the arc ends.
struct ArcText: View {
    let text: String
    let radius: CGFloat
    let size: CGFloat
    let weight: UIFont.Weight
    let tracking: CGFloat
    let top: Bool
    let color: Color

    private var font: UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
    }

    /// The characters that fit on most of the half circle, with their widths.
    private var glyphs: [(character: String, width: CGFloat)] {
        let font = font
        let measure = { (s: String) in (s as NSString).size(withAttributes: [.font: font]).width + tracking }
        let room = .pi * radius * 0.86
        var result: [(String, CGFloat)] = []
        var used: CGFloat = 0
        let characters = text.map(String.init)
        for (i, character) in characters.enumerated() {
            let width = measure(character)
            let ellipsis = i < characters.count - 1 ? measure("…") : 0
            if used + width + ellipsis > room {
                result.append(("…", measure("…")))
                break
            }
            result.append((character, width))
            used += width
        }
        return result
    }

    var body: some View {
        let glyphs = glyphs
        let total = glyphs.reduce(0) { $0 + $1.width }
        let font = Font(font as CTFont)
        ZStack {
            ForEach(glyphs.indices, id: \.self) { i in
                let along = glyphs[..<i].reduce(0) { $0 + $1.width } + glyphs[i].width / 2 - total / 2
                let phi = top ? -.pi / 2 + along / radius : .pi / 2 - along / radius
                Text(glyphs[i].character)
                    .font(font)
                    .foregroundStyle(color)
                    .fixedSize()
                    .rotationEffect(.radians(top ? phi + .pi / 2 : phi - .pi / 2))
                    .offset(x: cos(phi) * radius, y: sin(phi) * radius)
            }
        }
        // A new title replaces the old one as a whole, rather than moving each letter to its new place.
        .id(text)
        .transition(.opacity)
        .accessibilityHidden(true)
    }
}

/// The countdown before From the start, as the Mac's karaoke draws it: a ring that empties second by second, warms
/// from amber to red, and pulses once, twice, then three times a second as it nears the end. With Reduce Motion it
/// keeps only the colour.
struct CountdownRing: View {
    let seconds: Int
    var total = 3
    let diameter: CGFloat
    @State private var tickAt = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func urgency(_ left: Double) -> Double {
        let span = Double(max(2, min(total, 6)))
        return max(0, min(1, (span - left) / (span - 1)))
    }

    var body: some View {
        TimelineView(.animation) { context in
            let since = max(0, context.date.timeIntervalSince(tickAt))
            let left = Double(seconds) - min(1, since)
            let heat = urgency(left)
            let accent = Color(red: 0.97 + 0.03 * heat, green: 0.71 - 0.39 * heat, blue: 0.36)
            let beats = 1 + Int(urgency(Double(seconds)) * 2.99)
            let phase = (since * Double(beats)).truncatingRemainder(dividingBy: 1)
            let pulse = reduceMotion ? 0 : exp(-phase * 5)
            let fraction = min(1, CGFloat(seconds) / CGFloat(max(1, total)))
            ZStack {
                Circle().stroke(.white.opacity(0.16), lineWidth: diameter * 0.05)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(AngularGradient(colors: [accent.opacity(0.55), accent], center: .center,
                                            startAngle: .degrees(0), endAngle: .degrees(360 * fraction)),
                            style: StrokeStyle(lineWidth: diameter * (0.05 + 0.015 * heat * pulse), lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: accent.opacity(0.6 + 0.3 * heat), radius: diameter * (0.04 + 0.12 * heat * pulse))
                    .animation(.linear(duration: 1), value: fraction)
                Text("\(seconds)")
                    .font(.system(size: diameter * 0.42, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.mix(with: accent, by: 0.55 * heat))
                    .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.snappy(duration: 0.3), value: seconds)
            }
            .frame(width: diameter, height: diameter)
            .scaleEffect(1 + (0.02 + 0.08 * heat) * pulse)
        }
        .onChange(of: seconds) { tickAt = Date() }
        .allowsHitTesting(false)
    }
}

/// The record's touches, in UIKit so that a tap waits for a double tap to fail and a slide and a long press stay apart
/// the way the system's own controls keep them.
private struct RecordTouch: UIViewRepresentable {
    var tap: () -> Void
    var doubleTap: () -> Void
    var longPress: () -> Void
    var slide: (Edge) -> Void
    var hot: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> CircleTouchView {
        let view = CircleTouchView()
        view.backgroundColor = .clear
        let coordinator = context.coordinator
        view.onHot = { coordinator.parent.hot($0) }
        let double = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.doubleTapped))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped))
        single.require(toFail: double)
        let press = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.pressed(_:)))
        press.minimumPressDuration = 0.5
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.panned(_:)))
        pan.maximumNumberOfTouches = 1
        for recognizer in [double, single, press, pan] { view.addGestureRecognizer(recognizer) }
        return view
    }

    func updateUIView(_ view: CircleTouchView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject {
        var parent: RecordTouch
        init(_ parent: RecordTouch) { self.parent = parent }

        @objc func tapped() { parent.tap() }
        @objc func doubleTapped() { parent.doubleTap() }
        @objc func pressed(_ recognizer: UILongPressGestureRecognizer) {
            if recognizer.state == .began { parent.longPress() }
        }

        @objc func panned(_ recognizer: UIPanGestureRecognizer) {
            guard recognizer.state == .ended, let view = recognizer.view else { return }
            let moved = recognizer.translation(in: view), speed = recognizer.velocity(in: view)
            if abs(moved.y) > abs(moved.x) {
                if abs(moved.y) > 40 || abs(speed.y) > 400 { parent.slide(moved.y < 0 ? .top : .bottom) }
            } else if abs(moved.x) > 40 || abs(speed.x) > 400 {
                parent.slide(moved.x < 0 ? .leading : .trailing)
            }
        }
    }
}

/// Takes only the touches inside its circle, so the corners of its square fall through to the ring.
final class CircleTouchView: UIView {
    var onHot: ((Bool) -> Void)?

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let radius = min(bounds.width, bounds.height) / 2
        return hypot(point.x - bounds.midX, point.y - bounds.midY) <= radius
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        onHot?(true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        onHot?(false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        onHot?(false)
    }
}
