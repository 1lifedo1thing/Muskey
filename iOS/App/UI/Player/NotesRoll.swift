import SwiftUI

/// The transcribed notes in the record's place, as a piano roll that moves under a fixed line while the song plays. A
/// tap seeks to the moment under it.
struct NotesRoll: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.padPlayer) private var pad
    let sheet: NotesSheet

    /// Points per second of the song on an iPhone. A wider iPad card moves faster, so the same few seconds fill it.
    private static let speed: CGFloat = 90
    /// The tallest row of a pitch: 16 points on an iPhone, and more on an iPad, whose card is as tall as its rows.
    private static let phoneRow: CGFloat = 16
    private static let padRow: CGFloat = 24
    private static let top: CGFloat = 44
    private static let bottom: CGFloat = 12

    private func speed(width: CGFloat) -> CGFloat {
        pad == nil ? Self.speed : max(Self.speed, ((width - Self.labels) / 6).rounded())
    }
    /// Where the moving line sits, as a share of the width.
    private static let line: CGFloat = 0.3
    private static let labels: CGFloat = 30

    var body: some View {
        let low = (sheet.notes.map(\.pitch).min() ?? 60) - 2
        let high = (sheet.notes.map(\.pitch).max() ?? 72) + 2
        if pad == nil {
            card(low: low, high: high)
        } else {
            // On an iPad the card is as tall as its rows, in the middle of the room, instead of a large empty sheet.
            GeometryReader { space in
                let rows = CGFloat(max(1, high - low + 1))
                let row = min(Self.padRow, (space.size.height - Self.top - Self.bottom) / rows)
                card(low: low, high: high)
                    .frame(height: min(space.size.height, Self.top + Self.bottom + row * rows))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func card(low: Int, high: Int) -> some View {
        let player = model.player
        let shape = RoundedRectangle(cornerRadius: pad == nil ? 16 : 30, style: .continuous)
        return GeometryReader { space in
            TimelineView(.animation(paused: !player.isPlaying)) { _ in
                let now = player.engine.currentTime
                Canvas { context, size in
                    draw(in: &context, size: size, now: now, low: low, high: high)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { point in
                let lineX = Self.labels + (space.size.width - Self.labels) * Self.line
                player.seek(to: player.engine.currentTime + Double((point.x - lineX) / speed(width: space.size.width)))
                Haptics.tick()
            }
        }
        .overlay(alignment: .topTrailing) {
            Text(sheet.stem.name)
                .font(Theme.font(12, .bold))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(Theme.fill, in: .capsule)
                .padding(pad == nil ? 10 : 14)
                .accessibilityHidden(true)
        }
        .modifier(NotesCard(shape: shape, glass: pad != nil))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sheet.stem.name)
        .accessibilityIdentifier("notes")
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, now: TimeInterval, low: Int, high: Int) {
        let rows = max(1, high - low + 1)
        let top = Self.top
        let bottom = Self.bottom
        let speed = speed(width: size.width)
        let rowHeight = min(pad == nil ? Self.phoneRow : Self.padRow, (size.height - top - bottom) / CGFloat(rows))
        let rollTop = top + max(0, (size.height - top - bottom - rowHeight * CGFloat(rows)) / 2)
        let left = Self.labels
        let lineX = left + (size.width - left) * Self.line
        func y(of pitch: Int) -> CGFloat { rollTop + CGFloat(high - pitch) * rowHeight }

        // The rows of the black keys are darker, like the keys of a piano on its side. On the wide iPad card they fade
        // away from the line, so the card reads as notes rather than as grey stripes.
        let stripe: GraphicsContext.Shading = pad == nil ? .color(Theme.ink.opacity(0.045)) : .linearGradient(
            Gradient(stops: [.init(color: Theme.ink.opacity(0.012), location: 0),
                             .init(color: Theme.ink.opacity(0.04), location: Self.line),
                             .init(color: Theme.ink.opacity(0.008), location: 1)]),
            startPoint: CGPoint(x: left, y: 0), endPoint: CGPoint(x: size.width, y: 0))
        for pitch in low ... high {
            let black = [1, 3, 6, 8, 10].contains(((pitch % 12) + 12) % 12)
            let rect = CGRect(x: left, y: y(of: pitch), width: size.width - left, height: rowHeight)
            if black { context.fill(Path(rect), with: stripe) }
            if pitch % 12 == 0 {
                var divider = Path()
                divider.move(to: CGPoint(x: left, y: rect.maxY))
                divider.addLine(to: CGPoint(x: size.width, y: rect.maxY))
                context.stroke(divider, with: .color(Theme.ink.opacity(0.1)), lineWidth: 1)
                let label = context.resolve(Text("C\(pitch / 12 - 1)").font(Theme.font(10, .bold)).foregroundStyle(Theme.muted))
                context.draw(label, at: CGPoint(x: left - 6, y: rect.midY), anchor: .trailing)
            }
        }

        let honey = Color(Theme.honey)
        var lit = context
        lit.addFilter(.shadow(color: Color(Theme.oklch(0.8, 0.16, 74, scheme == .dark ? 0.8 : 0.6)), radius: 6))
        for note in sheet.notes {
            let x = lineX + CGFloat(note.start - now) * speed
            let width = max(3, CGFloat(note.duration) * speed - 1.5)
            guard x + width > left, x < size.width else { continue }
            let rect = CGRect(x: max(left, x), y: y(of: note.pitch) + 1, width: min(width, x + width - left), height: max(2, rowHeight - 2))
            let shape = Path(roundedRect: rect, cornerRadius: min(4, rect.height / 2))
            let playing = note.start <= now && now < note.start + note.duration
            if playing {
                lit.fill(shape, with: .color(honey))
            } else {
                context.fill(shape, with: .color(honey.opacity(note.start + note.duration <= now ? 0.35 : 0.7)))
            }
        }

        var playhead = Path()
        playhead.move(to: CGPoint(x: lineX, y: rollTop - 6))
        playhead.addLine(to: CGPoint(x: lineX, y: rollTop + rowHeight * CGFloat(rows) + 6))
        context.stroke(playhead, with: .color(Theme.ink.opacity(0.8)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }
}

/// The notes' card: white with a thin line on an iPhone, where it stands in the record's place, and glass on an iPad,
/// like the cards of the dock beside it.
private struct NotesCard<S: InsettableShape>: ViewModifier {
    let shape: S
    let glass: Bool

    func body(content: Content) -> some View {
        if glass {
            content
                .clipShape(shape)
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(Theme.card, in: shape)
                .overlay(shape.strokeBorder(Theme.cardLine, lineWidth: 1))
                .clipShape(shape)
        }
    }
}
