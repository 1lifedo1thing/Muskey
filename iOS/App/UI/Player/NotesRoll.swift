import SwiftUI

/// The transcribed notes in the record's place, as a piano roll that moves under a fixed line while the song plays. A
/// tap seeks to the moment under it.
struct NotesRoll: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let sheet: NotesSheet

    /// Points per second of the song.
    private static let speed: CGFloat = 90
    /// Where the moving line sits, as a share of the width.
    private static let line: CGFloat = 0.3
    private static let labels: CGFloat = 30

    var body: some View {
        let player = model.player
        let low = (sheet.notes.map(\.pitch).min() ?? 60) - 2
        let high = (sheet.notes.map(\.pitch).max() ?? 72) + 2
        GeometryReader { space in
            TimelineView(.animation(paused: !player.isPlaying)) { _ in
                let now = player.engine.currentTime
                Canvas { context, size in
                    draw(in: &context, size: size, now: now, low: low, high: high)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { point in
                let lineX = Self.labels + (space.size.width - Self.labels) * Self.line
                player.seek(to: player.engine.currentTime + Double((point.x - lineX) / Self.speed))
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
                .padding(10)
                .accessibilityHidden(true)
        }
        .background(Theme.card, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.cardLine, lineWidth: 1))
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sheet.stem.name)
        .accessibilityIdentifier("notes")
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, now: TimeInterval, low: Int, high: Int) {
        let rows = max(1, high - low + 1)
        let top: CGFloat = 44
        let bottom: CGFloat = 12
        let rowHeight = min(16, (size.height - top - bottom) / CGFloat(rows))
        let rollTop = top + max(0, (size.height - top - bottom - rowHeight * CGFloat(rows)) / 2)
        let left = Self.labels
        let lineX = left + (size.width - left) * Self.line
        func y(of pitch: Int) -> CGFloat { rollTop + CGFloat(high - pitch) * rowHeight }

        // The rows of the black keys are darker, like the keys of a piano on its side.
        for pitch in low ... high {
            let black = [1, 3, 6, 8, 10].contains(((pitch % 12) + 12) % 12)
            let rect = CGRect(x: left, y: y(of: pitch), width: size.width - left, height: rowHeight)
            if black { context.fill(Path(rect), with: .color(Theme.ink.opacity(0.045))) }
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
            let x = lineX + CGFloat(note.start - now) * Self.speed
            let width = max(3, CGFloat(note.duration) * Self.speed - 1.5)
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
