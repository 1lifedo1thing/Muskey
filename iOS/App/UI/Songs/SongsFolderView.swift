import SwiftUI

/// The songs of a folder: a section for each folder inside it, sorted by file name, which is the order that the
/// player plays them in. A folder of more than 40 songs gets a heading for each letter and the letters down the
/// right edge, as on the web remote.
struct SongsFolderView: View {
    let folder: FolderRef
    let state: SongsState
    @Environment(AppModel.self) private var model

    private enum Item: Identifiable {
        case letter(String, id: String)
        case song(Song)
        var id: String {
            switch self {
            case let .letter(_, id): id
            case let .song(song): song.id
            }
        }
    }

    private var title: String {
        switch folder {
        case .iPhone: "iPhone"
        case let .mac(macID, root): "\(root) (\(state.macName(macID) ?? ""))"
        }
    }

    var body: some View {
        let groups = model.library.groups(in: folder, player: model.player)
        let lettered = groups.filter { $0.songs.count > 40 }
        let letters = lettered.flatMap { group in Set(group.songs.map(Library.letter)).map { (letter: $0, id: "letter.\(group.id).\($0)") } }
        var firstByLetter: [String: String] = [:]
        for entry in letters where firstByLetter[entry.letter] == nil { firstByLetter[entry.letter] = entry.id }
        let stripLetters = firstByLetter.keys.sorted { ($0 == "#" ? "~" : $0) < ($1 == "#" ? "~" : $1) }

        return ScrollViewReader { proxy in
            List {
                if groups.isEmpty {
                    Section {
                        Text("Add songs to On My iPhone › Muskey in the Files app")
                            .font(Theme.font(15))
                            .foregroundStyle(Theme.muted.opacity(0.7))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    }
                    .listRowBackground(Color.clear)
                }
                ForEach(groups) { group in
                    Section {
                        ForEach(items(of: group)) { item in
                            switch item {
                            case let .letter(letter, _):
                                Text(letter)
                                    .font(Theme.font(13, .bold))
                                    .foregroundStyle(Theme.honeyText)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 4, trailing: 20))
                                    .listRowBackground(ZStack { Theme.card; Theme.fill.opacity(0.75) })
                                    .listRowSeparator(.hidden)
                                    .accessibilityAddTraits(.isHeader)
                            case let .song(song):
                                SongsRow(song: song, context: .folder(id: group.id), subtitle: song.artist, state: state, testID: "folder")
                                    .songsSwipes(song, state: state)
                                    .listRowBackground(Theme.card)
                            }
                        }
                    } header: {
                        if let name = group.name { SongsFolderHeading(name: name, place: group.id + "/", folder: folder, state: state) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .listSectionSpacing(14)
            .environment(\.defaultMinListRowHeight, 30)
            .songsMiniPlayerRoom(model.player.song)
            .overlay(alignment: .trailing) {
                if !stripLetters.isEmpty {
                    SongsLetterStrip(letters: stripLetters) { letter in
                        if let id = firstByLetter[letter] { proxy.scrollTo(id, anchor: .top) }
                    }
                    // The letters stay above the glass controls and the mini player.
                    .padding(.bottom, SongsMiniPlayer.room(model.player.song))
                }
            }
        }
        .songsPullToFlip(song: model.player.song)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .containerBackground(Theme.background, for: .navigation)
    }

    private func items(of group: FolderGroup) -> [Item] {
        guard group.songs.count > 40 else { return group.songs.map(Item.song) }
        var items: [Item] = []
        var last: String?
        for song in group.songs {
            let letter = Library.letter(of: song)
            if letter != last {
                items.append(.letter(letter, id: "letter.\(group.id).\(letter)"))
                last = letter
            }
            items.append(.song(song))
        }
        return items
    }
}

/// The heading of a folder inside the opened one, with the More menu that hides or deletes the folder and everything in
/// it. A Delete that failed shows its red pill here in place of the menu.
private struct SongsFolderHeading: View {
    /// The folder's path inside the opened one, like "Ada Vale › Low Tide".
    let name: String
    /// The folder's place, as `HiddenSet.place` writes it.
    let place: String
    let folder: FolderRef
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let control = SongsControl.folder(place)
        SongsHeader(name) {
            if let failure = state.controlFailures[control] {
                SongsControlFailure(failure: failure) { state.clearFailure(control) }
            } else if state.working.contains(control) {
                ProgressView().controlSize(.small)
            } else {
                SongsMoreMenu {
                    Button { state.hide(hidden) } label: { Label("Hide Folder", systemImage: "eye.slash") }
                    Button(role: .destructive) {
                        let songs = model.library.songs(in: folder).filter { HiddenSet.place(of: $0)?.hasPrefix(place) == true }
                        state.askDelete(songs, name: shortName, from: control)
                    } label: { Label("Delete Folder", systemImage: "trash") }
                }
                .accessibilityIdentifier("folder-more.\(name)")
            }
        }
        .textCase(nil)
    }

    private var shortName: String { name.components(separatedBy: " › ").last ?? name }

    /// The folder as Settings > Hidden lists it: by its path from the top of the Mac's folder, and where it is.
    private var hidden: HiddenItem {
        switch folder {
        case .iPhone: .folder(place, name: name, mac: "iPhone")
        case let .mac(macID, root): .folder(place, name: "\(root) › \(name)", mac: state.macName(macID))
        }
    }
}

/// The letters down the right edge of a long folder. A tap or a slide over them scrolls to that letter.
private struct SongsLetterStrip: View {
    let letters: [String]
    let jump: (String) -> Void
    @State private var current: String?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(letters, id: \.self) { letter in
                Text(letter)
                    .font(Theme.font(11, .bold))
                    .foregroundStyle(Theme.honeyText)
                    .frame(width: 20, height: 15)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            let index = Int((value.location.y - 6) / 15)
            guard letters.indices.contains(index), letters[index] != current else { return }
            current = letters[index]
            Haptics.tick()
            jump(letters[index])
        }.onEnded { _ in current = nil })
        .padding(.trailing, 2)
        .accessibilityHidden(true)
    }
}
