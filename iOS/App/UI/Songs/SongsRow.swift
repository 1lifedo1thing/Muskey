import SwiftUI

/// Muted tints of the swipe actions. Their labels are white, so the tints stay dark enough in both modes, and dull
/// enough to sit next to the honey palette.
enum SongsTints {
    static let queue = Color(Theme.oklch(0.6, 0.1, 70))
    static let keep = Color(Theme.oklch(0.55, 0.06, 150))
    static let remove = Color(Theme.oklch(0.55, 0.15, 25))
    static let hide = Color(Theme.oklch(0.5, 0.02, 70))
}

/// A press that dims the row, like the web remote's `:active` rows. A List row with more than one button needs a
/// plain style on each, or the whole row presses them all.
struct SongsPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// What a song row shows on its left.
enum SongsRowLeading { case cover, track }

/// A song in a list of the songs face. A tap plays it from that list, which decides what plays next.
struct SongsRow: View {
    let song: Song
    let context: PlaybackContext
    var leading: SongsRowLeading = .cover
    var subtitle: String?
    /// A pill in place of the key, like the Mac's name on the song that the Mac plays from another app.
    var pill: String?
    let state: SongsState
    /// Where the row is, for UI tests: "album", "queue", "search", "folder", "nowplaying".
    var testID = "song"
    /// While Select is on for the row's list: whether the row is picked, and what a tap does instead of playing.
    var selected: Bool?
    var select: (() -> Void)?
    @Environment(AppModel.self) private var model

    private var isCurrent: Bool { model.player.song?.id == song.id }

    /// How much a song shows while it waits for a Mac that doesn't answer and has no copy on the iPhone.
    static let waitingOpacity = 0.4

    /// The song waits for a Mac that doesn't answer: the row is dimmed, and a tap says Not reachable.
    private var waiting: Bool {
        _ = state.version
        return !model.canPlay(song)
    }

    /// The shift that plays now for the current song, or the one saved for it.
    private var shift: Int {
        if isCurrent { return model.player.semitones }
        _ = state.version
        return model.player.memory[song]?.semitones ?? 0
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if let select { select() } else { state.play(song, context) }
            } label: { content }
                .buttonStyle(SongsPressStyle())
                .accessibilityAddTraits(selected == true ? .isSelected : [])
                .accessibilityValue(waiting && state.rowFailures[song.id] == nil ? "Not reachable" : "")
                .accessibilityIdentifier("\(testID).\(song.title)")
            if let failure = state.rowFailures[song.id] {
                if let retry = failure.retry {
                    SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText) { retry() }
                        .accessibilityIdentifier("row-retry")
                }
                SongsDismissButton { state.dismissRowFailure(song) }
                    .accessibilityIdentifier("row-dismiss")
            }
        }
    }

    private var content: some View {
        let dim = waiting ? Self.waitingOpacity : 1
        return HStack(spacing: 12) {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(selected ? Theme.honeyText : Theme.muted.opacity(0.45))
                    .contentTransition(.symbolEffect(.replace))
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            switch leading {
            case .cover:
                SongsCover(song: song, size: 44, radius: 10)
                    .opacity(dim)
            case .track:
                Group {
                    if isCurrent {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.honeyText)
                    } else {
                        Text(song.trackNumber > 0 ? "\(song.trackNumber)" : "·")
                            .font(Theme.font(15, .semibold))
                            .monospacedDigit()
                            // As faint as the veil over a cover allows, since the back of the riffle's cover lists
                            // these rows too.
                            .foregroundStyle(Theme.muted.opacity(CoverVeil.mutedOpacity))
                    }
                }
                .frame(width: 24)
                .opacity(dim)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Marquee {
                        Text(song.title)
                            .font(Theme.font(16, .semibold))
                            .foregroundStyle(Theme.ink)
                    }
                    badge
                }
                .opacity(dim)
                // The red pill takes the subtitle's place, so the title keeps its width beside Retry and the ✕.
                if let failure = state.rowFailures[song.id]?.pill {
                    Pill(text: failure.text, tint: Theme.redTint, textColor: Theme.redText)
                        .accessibilityIdentifier("row-failure")
                } else if let subtitle, !subtitle.isEmpty {
                    Marquee {
                        Text(subtitle)
                            .font(Theme.font(14))
                            .foregroundStyle(Theme.muted.opacity(0.8))
                    }
                    .opacity(dim)
                }
            }
            Spacer(minLength: 6)
            if state.keeping.contains(song.id) || state.checking.contains(song.id) || state.working.contains(.song(song.id)) {
                ProgressView().controlSize(.small)
            }
            if state.rowFailures[song.id] != nil {
                EmptyView()
            } else if let pill {
                Pill(text: pill, tint: Theme.blueTint, textColor: Theme.blueText)
                    .opacity(dim)
            } else if let key = song.key.flatMap(MusicKey.init) {
                SongsKeyPill(key: key, shift: shift)
                    .opacity(dim)
                    .accessibilityLabel(key.transposed(shift).longName)
                    .transition(.opacity)
            } else {
                // Analyze reads the song's key.
                SongsKeyWaiting(id: song.id)
            }
        }
        .animation(.easeOut(duration: 0.35), value: song.key)
        .frame(minHeight: 44)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var badge: some View {
        if !song.isLocal {
            if state.isKept(song) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.muted.opacity(0.55))
                    .accessibilityLabel("Kept on iPhone")
            } else if state.isCached(song) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.muted.opacity(0.55))
                    .accessibilityLabel("Cached on iPhone")
            }
        }
    }
}

extension View {
    /// Swipe right to queue; swipe left to delete the song (after the dialog), to hide it, or to keep a Mac song on the
    /// iPhone. Delete isn't a destructive role: the list would take the row away before the dialog asks.
    func songsSwipes(_ song: Song, state: SongsState) -> some View {
        songsSwipeActions(song.id, edge: .leading, state: state) {
            Button { state.enqueue([song]) } label: {
                Label("Queue", systemImage: "text.line.last.and.arrowtriangle.forward")
            }
            .tint(SongsTints.queue)
        }
        .songsSwipeActions(song.id, state: state) {
            Button { state.askDelete([song], name: song.title, from: .song(song.id)) } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(SongsTints.remove)
            Button { state.hide(.song(song)) } label: {
                Label("Hide", systemImage: "eye.slash")
            }
            .tint(SongsTints.hide)
            if case .mac = song.source, !state.isKept(song) {
                Button { state.keep(song) } label: {
                    Label("Keep on iPhone", systemImage: "arrow.down.circle")
                }
                .tint(SongsTints.keep)
            }
        }
    }

    /// Swipe buttons on a row of the songs face. While they show, the record and the glass button at the bottom right
    /// fade out, since a row at their height would have its buttons under them. A row that goes away with its buttons
    /// open counts as closed.
    func songsSwipeActions(_ id: String, edge: HorizontalEdge = .trailing, allowsFullSwipe: Bool = true, state: SongsState,
                           @ViewBuilder content: () -> some View) -> some View {
        let key = "\(id)|\(edge == .leading ? "leading" : "trailing")"
        return swipeActions(edge: edge, allowsFullSwipe: allowsFullSwipe, content: content) { shown in
            state.swipesShown(key, shown)
        }
        .onDisappear { state.swipesShown(key, false) }
    }
}
