import SwiftUI

/// Settings > Help > Gestures: every gesture of Now Playing and Songs, as a menu lists its shortcuts. The action is the
/// row's name, a condition goes under it, and the gesture is on the right where a menu has its keys.
struct GesturesPage: View {
    @State private var face: Face = .player

    var body: some View {
        List {
            Section {
                Picker("Face", selection: $face) {
                    Text("Now Playing").tag(Face.player)
                    Text("Songs").tag(Face.songs)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("gestures-face")
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            ForEach(face == .player ? GestureGroup.player : GestureGroup.songs) { group in
                Section {
                    ForEach(group.lines) { line in
                        GestureRow(line: line)
                            .listRowBackground(Theme.card)
                    }
                } header: {
                    SongsHeader(group.title)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listSectionSpacing(14)
        .background(Theme.background)
        .navigationTitle("Gestures")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A line of the cheatsheet: what happens, when it happens if not always, and the gesture.
struct GestureLine: Identifiable {
    let gesture: String
    let action: String
    var condition: String?

    var id: String { gesture + action }

    init(_ gesture: String, _ action: String, _ condition: String? = nil) {
        self.gesture = gesture
        self.action = action
        self.condition = condition
    }
}

/// The gestures of one part of a face.
struct GestureGroup: Identifiable {
    let title: String
    let lines: [GestureLine]
    var id: String { title }

    static let player: [GestureGroup] = [
        GestureGroup(title: "Record", lines: [
            GestureLine("Tap", "Play or pause"),
            GestureLine("Double tap on the left side", "Previous song"),
            GestureLine("Double tap on the right side", "Next song"),
            GestureLine("Double tap on the top, bottom or middle", "Start over"),
            GestureLine("Long press", "Repeat song on or off"),
            GestureLine("Slide down", "Show the lyrics"),
            GestureLine("Slide up", "Show the track list", "only while the song plays from an album or a list"),
            GestureLine("Slide left", "Next song"),
            GestureLine("Slide right", "Previous song"),
        ]),
        GestureGroup(title: "Song title", lines: [
            GestureLine("Swipe left", "Next song"),
            GestureLine("Swipe right", "Previous song"),
        ]),
        GestureGroup(title: "Key ring", lines: [
            GestureLine("Tap a key", "Change to that key"),
            GestureLine("Flick up or down", "Relative keys on or off", "only for songs with a key"),
        ]),
        GestureGroup(title: "Lyrics", lines: [
            GestureLine("Tap a line", "Play from that line"),
            GestureLine("Pinch out", "Full screen lyrics"),
            GestureLine("Pinch in", "Lyrics on the disc", "only in full screen lyrics"),
            GestureLine("Swipe left or right", "Show the record"),
            GestureLine("Swipe up or down", "Show Songs", "only while the song has no lyrics"),
        ]),
        GestureGroup(title: "Track list", lines: [
            GestureLine("Tap a song", "Play it"),
            GestureLine("Slide down on the heading", "Show the record"),
            GestureLine("Pull down past the top", "Show the record"),
            GestureLine("Swipe left or right", "Show the record"),
        ]),
        GestureGroup(title: "Dock", lines: [
            GestureLine("Tap the top edge", "Open or close the dock"),
            GestureLine("Slide the top edge", "Open or close the dock"),
            GestureLine("Tap above the dock", "Close the dock", "only while it is open"),
            GestureLine("Swipe up or down on the skip buttons", "5 seconds or songs"),
            GestureLine("Long press on Loop", "Repeat song on or off"),
            GestureLine("Long press on Vocals", "Sing along from the start"),
        ]),
        GestureGroup(title: "Waveform", lines: [
            GestureLine("Tap or slide", "Seek"),
            GestureLine("Hold, then slide", "Loop a part"),
            GestureLine("Drag A or B", "Move the start or end of the loop"),
            GestureLine("Pinch", "Zoom in or out"),
            GestureLine("Tap the strip under it", "Seek in the whole song", "only while zoomed in"),
        ]),
        GestureGroup(title: "Tempo and instruments", lines: [
            GestureLine("Drag the tempo sideways", "Change the tempo"),
            GestureLine("Double tap the tempo", "Original tempo"),
            GestureLine("Swipe up or down on the tempo", "Double or halve the BPM", "only for songs with a BPM"),
            GestureLine("Tap an instrument", "Mute or unmute"),
            GestureLine("Slide an instrument up or down", "Change its volume"),
            GestureLine("Hold an instrument", "Solo"),
            GestureLine("Double tap an instrument", "Volume back to 100%"),
        ]),
        GestureGroup(title: "Screen edges", lines: [
            GestureLine("Swipe in from the left or right edge", "Show Songs"),
        ]),
    ]

    static let songs: [GestureGroup] = [
        GestureGroup(title: "Everywhere", lines: [
            GestureLine("Swipe in from the left or right edge", "Show Now Playing", "only while a song is loaded"),
            GestureLine("Pull down past the top", "Show Now Playing", "only while a song is loaded"),
            GestureLine("Tap the record at the bottom right", "Show Now Playing"),
            GestureLine("Long press on Record", "Show the recordings"),
        ]),
        GestureGroup(title: "Grid", lines: [
            GestureLine("Tap a sleeve", "Play the album"),
            GestureLine("Long press a sleeve", "Show the album's songs"),
            GestureLine("Slide on the letters at the right edge", "Jump to a letter", "only in A–Z, with more than 24 albums"),
        ]),
        GestureGroup(title: "Vinyl cabinet", lines: [
            GestureLine("Slide up or down", "Riffle through the albums", "side to side in landscape"),
            GestureLine("Tap the front sleeve", "Play the album"),
            GestureLine("Tap another sleeve", "Bring it to the front"),
            GestureLine("Long press the front sleeve", "Show the album's songs"),
            GestureLine("Swipe the front cover sideways", "Turn it over", "up or down in landscape"),
            GestureLine("Swipe the heading on the back sideways", "Turn the cover back"),
        ]),
        GestureGroup(title: "Song rows", lines: [
            GestureLine("Tap", "Play"),
            GestureLine("Swipe right", "Queue"),
            GestureLine("Swipe left", "Delete, Hide or Keep on iPhone", "Keep on iPhone only for Mac songs"),
            GestureLine("Long press a record in Recents", "Queue, Keep on iPhone, Hide or Delete"),
            GestureLine("Swipe left on a folder", "Hide or Remove", "Remove only for a folder of the Mac"),
        ]),
    ]
}

/// One line of the cheatsheet: the action and its condition on the left, the gesture on the right.
private struct GestureRow: View {
    let line: GestureLine

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(line.action)
                    .font(Theme.font(16, .semibold))
                    .foregroundStyle(Theme.ink)
                if let condition = line.condition {
                    Text("(\(condition))")
                        .font(Theme.font(13))
                        .foregroundStyle(Theme.muted.opacity(0.7))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(line.gesture)
                .font(Theme.font(14, .medium))
                .foregroundStyle(Theme.muted.opacity(0.85))
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 170, alignment: .trailing)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.action)
        .accessibilityValue([line.gesture, line.condition].compactMap { $0 }.joined(separator: ", "))
    }
}
