import SwiftUI

/// Settings > Song title: a picture tile for each place, drawn as a small player like the web remote's tiles.
struct SongTitleTiles: View {
    @Binding var selection: SongTitlePlace

    var body: some View {
        HStack(spacing: 8) {
            ForEach(SongTitlePlace.allCases) { place in
                let selected = selection == place
                Button {
                    Haptics.tick()
                    selection = place
                } label: {
                    VStack(spacing: 4) {
                        SongTitlePicture(place: place)
                            .aspectRatio(120 / 84, contentMode: .fit)
                            .frame(maxWidth: 96)
                        Text(place.name)
                            .font(Theme.font(12, .semibold))
                            .foregroundStyle(selected ? Theme.ink : Theme.muted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 6)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity)
                    .background(Theme.card, in: .rect(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(selected ? SongsPalette.honey : Theme.cardLine, lineWidth: selected ? 2 : 0.5)
                    }
                }
                .buttonStyle(SongsPressStyle())
                .accessibilityLabel(place.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("title-tile.\(place.rawValue)")
            }
        }
        // The list rounds its sections' corners wider than the tiles' and would cut into the outer tiles.
        .padding(4)
        .animation(.easeOut(duration: 0.2), value: selection)
    }
}

/// The web remote's `.title-tiles` pictures (a 120 × 84 drawing): the two round buttons, the ring and the record,
/// and the title and artist as bars where the setting puts them.
struct SongTitlePicture: View {
    let place: SongTitlePlace

    var body: some View {
        Canvas { context, size in
            let s = min(size.width / 120, size.height / 84)
            context.translateBy(x: (size.width - 120 * s) / 2, y: (size.height - 84 * s) / 2)
            context.scaleBy(x: s, y: s)

            func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            }
            func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: h / 2)
            }
            func ring(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
                context.fill(circle(x, y, r), with: .color(Theme.ink.opacity(0.08)))
                context.stroke(circle(x, y, r), with: .color(Theme.ink.opacity(0.14)), lineWidth: 0.8)
            }
            func record(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, label: CGFloat) {
                context.fill(circle(x, y, r), with: .color(Theme.vinyl))
                context.fill(circle(x, y, label), with: .color(SongsPalette.honey))
            }
            let titleColor = GraphicsContext.Shading.color(Theme.ink)
            let artistColor = GraphicsContext.Shading.color(Theme.muted.opacity(0.6))

            context.fill(circle(13, 10, 4.5), with: .color(Theme.ink.opacity(0.22)))
            context.fill(circle(107, 10, 4.5), with: .color(Theme.ink.opacity(0.22)))

            switch place {
            case .below:
                ring(60, 38, 21)
                record(60, 38, 13, label: 4.6)
                context.fill(bar(37, 64, 46, 5), with: titleColor)
                context.fill(bar(46, 72, 28, 3.5), with: artistColor)
            case .cover:
                ring(60, 44, 27)
                context.fill(circle(60, 44, 16.7), with: .color(Color(Theme.oklch(0.45, 0.08, 30))))
                context.fill(bar(48, 38, 24, 5), with: .color(.white))
                context.fill(bar(52, 46, 16, 3.5), with: .color(.white.opacity(0.7)))
            case .top:
                context.fill(bar(40, 5, 40, 5), with: titleColor)
                context.fill(bar(48, 13, 24, 3.5), with: artistColor)
                ring(60, 48, 25)
                record(60, 48, 15.5, label: 5.5)
            case .grooves:
                ring(60, 44, 27)
                record(60, 44, 16.7, label: 5.9)
                var top = Path()
                top.addArc(center: CGPoint(x: 60, y: 42), radius: 11.5, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
                context.stroke(top, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                var bottom = Path()
                bottom.addArc(center: CGPoint(x: 60, y: 47), radius: 10.5, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
                context.stroke(bottom, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}
