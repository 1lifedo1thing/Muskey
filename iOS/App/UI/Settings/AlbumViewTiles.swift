import SwiftUI

/// Settings > Album view and its Setup page: a picture tile for the grid, the vinyl cabinet and Automatic, which shows
/// half of each.
struct AlbumViewTiles: View {
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let selection = model.settings.albumView
        HStack(spacing: 8) {
            ForEach(AlbumView.allCases) { view in
                let selected = selection == view
                Button {
                    Haptics.tick()
                    withAnimation(.snappy(duration: 0.3)) { state.setAlbumView(view) }
                } label: {
                    VStack(spacing: 4) {
                        AlbumViewPicture(view: view)
                            .aspectRatio(120 / 84, contentMode: .fit)
                            .frame(maxWidth: 104)
                        Text(view.name)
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
                .accessibilityLabel(view.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("album-view-tile.\(view.rawValue)")
            }
        }
        // The list rounds its sections' corners wider than the tiles' and would cut into the outer tiles.
        .padding(4)
        .animation(.easeOut(duration: 0.2), value: selection)
    }

    /// Where each view shows, under the tiles, since Automatic's choice isn't in its picture alone.
    static func line(_ view: AlbumView) -> String {
        switch view {
        case .automatic: "Grid in A–Z, vinyl cabinet in Smart and Random"
        case .grid: "Grid in every order"
        case .cabinet: "Vinyl cabinet in every order"
        }
    }
}

/// A 120 × 84 drawing of the albums: rows of small sleeves for the grid, a large sleeve in front of the thin edges of
/// the others for the vinyl cabinet, and for Automatic the grid's left half beside the cabinet's right half.
struct AlbumViewPicture: View {
    let view: AlbumView

    var body: some View {
        Canvas { context, size in
            let s = min(size.width / 120, size.height / 84)
            context.translateBy(x: (size.width - 120 * s) / 2, y: (size.height - 84 * s) / 2)
            context.scaleBy(x: s, y: s)

            let sleeve = GraphicsContext.Shading.color(Theme.ink.opacity(0.16))
            let front = GraphicsContext.Shading.color(Color(Theme.oklch(0.45, 0.08, 30)))
            let label = GraphicsContext.Shading.color(Theme.muted.opacity(0.35))

            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat = 1.5) -> Path {
                Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r)
            }
            /// Three columns of sleeves, each with its title as a bar under it, from `x` across `width`.
            func grid(from x: CGFloat, width: CGFloat, columns: Int) {
                let gap: CGFloat = 5
                let side = (width - gap * CGFloat(columns - 1)) / CGFloat(columns)
                for row in 0 ..< 2 {
                    for column in 0 ..< columns {
                        let left = x + CGFloat(column) * (side + gap)
                        let top = 10 + CGFloat(row) * (side + 11)
                        context.fill(rect(left, top, side, side), with: row == 0 && column == 0 ? front : sleeve)
                        context.fill(rect(left, top + side + 3, side * 0.7, 2.6, 1.3), with: label)
                    }
                }
            }
            /// The front sleeve with the edges of the sleeves before and after it, thinner away from it, centred on `x`.
            func cabinet(centre x: CGFloat, side: CGFloat) {
                let top = (84 - side) / 2
                for step in 1 ... 4 {
                    let inset = CGFloat(step) * side * 0.06
                    let height = max(1.2, 3.4 - CGFloat(step) * 0.55)
                    let opacity = 0.2 - Double(step) * 0.03
                    let width = side - inset * 2
                    context.fill(rect(x - width / 2, top - CGFloat(step) * 4.2, width, height, 0.8), with: .color(Theme.ink.opacity(opacity)))
                    context.fill(rect(x - width / 2, top + side + CGFloat(step) * 4.2 - height, width, height, 0.8),
                                 with: .color(Theme.ink.opacity(opacity)))
                }
                context.fill(rect(x - side / 2, top, side, side, 2), with: front)
                context.fill(rect(x - side * 0.3, top + side * 0.72, side * 0.6, 3.4, 1.7), with: .color(.white.opacity(0.85)))
            }

            switch view {
            case .grid:
                grid(from: 14, width: 92, columns: 3)
            case .cabinet:
                cabinet(centre: 60, side: 44)
            case .automatic:
                grid(from: 8, width: 46, columns: 2)
                context.fill(rect(59.5, 12, 1, 60, 0.5), with: .color(Theme.ink.opacity(0.12)))
                cabinet(centre: 89, side: 32)
            }
        }
        .accessibilityHidden(true)
    }
}
