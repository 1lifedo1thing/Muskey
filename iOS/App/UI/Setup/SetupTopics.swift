import SwiftUI
import UniformTypeIdentifiers

// The topics of Setup, which the first launch shows one a page and Settings > Help > Setup shows together. Each one
// does what it explains: Pair a Mac opens the pairing sheet, Choose Folder opens Files, Sync Now syncs.

/// A sentence of Setup, in the muted text colour.
struct SetupText: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Theme.font(16))
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A numbered step, with its number in a faint circle.
struct SetupStep: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(Theme.font(13, .bold))
                .foregroundStyle(Theme.muted)
                .frame(width: 22, height: 22)
                .background(Theme.fill, in: .circle)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            Text(text)
                .font(Theme.font(16))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The title of a part of a Setup page, like On this iPhone.
struct SetupHeading: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Theme.font(13, .semibold))
            .foregroundStyle(Theme.muted.opacity(0.8))
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: Mac

/// Pairing with Muskey on a Mac: where the code is on the Mac, Pair a Mac, and the Mac it paired with.
struct SetupMacTopic: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    @State private var pairing = false

    /// The current Mac, read with `version` since the Mac isn't observable.
    private var paired: String? {
        _ = state.version
        return model.mac?.current?.name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SetupText("Muskey for Mac shares its songs with this iPhone and can separate vocals faster.")
            VStack(alignment: .leading, spacing: 10) {
                SetupStep(number: 1, text: "On the Mac, open Muskey's Settings > Remote and turn on Web remote.")
                SetupStep(number: 2, text: "Scan the code that shows under it.")
            }
            HStack(spacing: 10) {
                SongsCapsuleButton(title: "Pair a Mac", systemImage: "qrcode.viewfinder", tint: SongsPalette.honey,
                                   textColor: SongsPalette.honeyInk, height: 40) {
                    Haptics.tap()
                    pairing = true
                }
                .accessibilityIdentifier("setup-pair")
                if let paired {
                    Pill(text: "Paired with \(paired)", tint: Theme.sageTint, textColor: Theme.sageText)
                        .lineLimit(1)
                        .accessibilityIdentifier("setup-paired")
                }
            }
        }
        .sheet(isPresented: $pairing) {
            PairingSheet(state: state).environment(model).testAnimationsOff()
        }
    }
}

// MARK: Songs on this iPhone

/// Songs on the iPhone: Choose Folder copies the songs of a folder in Files into the Muskey folder, and Open Files
/// shows the Muskey folder in the Files app.
struct SetupPhoneTopic: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var choosing = false
    @State private var status: CopyStatus?
    /// The folder of the last copy, which Retry copies again.
    @State private var picked: URL?

    enum CopyStatus: Equatable {
        case copying(FolderImport.Progress)
        case added(Int)
        case failed(FolderImport.Failure)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SetupText("Songs in On My iPhone > Muskey in the Files app play without a Mac.")
            HStack(spacing: 10) {
                SongsCapsuleButton(title: "Choose Folder", systemImage: "folder", tint: Theme.fill, textColor: Theme.ink, height: 40) {
                    Haptics.tap()
                    choosing = true
                }
                .disabled(copying)
                .accessibilityIdentifier("setup-choose-folder")
                SongsCapsuleButton(title: "Open Files", tint: Theme.fill, textColor: Theme.ink, height: 40) {
                    if let url = URL(string: "shareddocuments://" + Library.folder.path) { openURL(url) }
                }
                .accessibilityIdentifier("setup-open-files")
            }
            if let status { statusRow(status) }
        }
        .animation(.snappy(duration: 0.25), value: status)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard case let .success(folder) = result else { return }
            copy(folder)
        }
    }

    private var copying: Bool {
        if case .copying = status { return true }
        return false
    }

    @ViewBuilder private func statusRow(_ status: CopyStatus) -> some View {
        HStack(spacing: 8) {
            switch status {
            case let .copying(progress):
                Pill(text: "Copying \(spacedCount(progress.done)) of \(spacedCount(progress.total))", tint: Theme.honeyTint, textColor: Theme.honeyText)
                    .accessibilityIdentifier("setup-copy-status")
            case let .added(count):
                Pill(text: count == 1 ? "1 song added" : "\(spacedCount(count)) songs added", tint: Theme.sageTint, textColor: Theme.sageText)
                    .accessibilityIdentifier("setup-copy-status")
            case let .failed(failure):
                if case let .noSongs(name) = failure {
                    Pill(text: "No songs in \(name)", tint: Theme.redTint, textColor: Theme.redText)
                        .lineLimit(1)
                        .accessibilityIdentifier("setup-copy-status")
                } else {
                    Pill(text: "Copy failed", tint: Theme.redTint, textColor: Theme.redText)
                        .accessibilityIdentifier("setup-copy-status")
                    if let picked {
                        SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText) { copy(picked) }
                    }
                }
                SongsDismissButton { self.status = nil }
            }
        }
    }

    private func copy(_ folder: URL) {
        picked = folder
        status = .copying(FolderImport.Progress(done: 0, total: 0))
        let root = Library.folder
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try FolderImport.copy(folder, into: root) { progress in
                        Task { @MainActor in
                            if case .copying = status { status = .copying(progress) }
                        }
                    }
                }
            }.value
            switch result {
            case let .success(count):
                Haptics.flip()
                status = .added(count)
                await model.library.scanLocal()
            case let .failure(error):
                Haptics.tap()
                status = .failed(error as? FolderImport.Failure ?? .unreadable)
            }
        }
    }
}

// MARK: Synced folder

/// The Mac's Synced folder: which one it is, as the last sync named it, and Sync Now. It is chosen on the Mac.
struct SetupSyncedTopic: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    @State private var syncing = false
    @State private var failed = false

    private var folder: String {
        _ = state.version
        guard let folder = model.settings.syncedFolder, !folder.isEmpty else { return "None" }
        let name = (folder as NSString).lastPathComponent
        guard let mac = model.mac?.current?.name else { return name }
        return "\(name) on \(mac)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SetupText("Songs of the Mac's Synced folder are copied both ways. The folder is chosen in Muskey's Settings > Remote on the Mac.")
            HStack(spacing: 8) {
                Text("Folder")
                    .font(Theme.font(16, .semibold))
                    .foregroundStyle(Theme.ink)
                Pill(text: folder)
                    .lineLimit(1)
                    .accessibilityIdentifier("setup-synced-folder")
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                SongsCapsuleButton(title: "Sync Now", systemImage: "arrow.triangle.2.circlepath", tint: Theme.fill, textColor: Theme.ink, height: 40) {
                    sync()
                }
                .disabled(syncing)
                .accessibilityIdentifier("setup-sync")
                if syncing {
                    Pill(text: "Syncing", tint: Theme.honeyTint, textColor: Theme.honeyText)
                } else if failed {
                    Pill(text: "Not reachable", tint: Theme.redTint, textColor: Theme.redText)
                        .accessibilityIdentifier("setup-sync-failure")
                    SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText) { sync() }
                    SongsDismissButton { failed = false }
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: syncing)
        .animation(.snappy(duration: 0.25), value: failed)
    }

    /// A Mac without a Synced folder answers the sync with an error that clears the folder's name, which is the answer
    /// that this needs, so only a Mac that doesn't answer shows as a failure.
    private func sync() {
        guard let mac = model.mac, !syncing else { return }
        Haptics.tap()
        syncing = true
        failed = false
        Task {
            do {
                try await mac.sync()
            } catch MacLink.Failure.noSyncedFolder {
            } catch {
                if mac.current.map({ mac.status(of: $0) }) != .connected { failed = true }
            }
            syncing = false
            state.version += 1
        }
    }
}

// MARK: Mac songs

/// Download or Stream for the songs of the Mac's Music folders, as two cards with what each one means.
struct SetupMacSongsChoice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 10) {
            card(.download, line: "Copied to the iPhone as they play, and kept for a week", symbol: "arrow.down.circle")
            card(.stream, line: "Played from the Mac, nothing stored on the iPhone", symbol: "dot.radiowaves.left.and.right")
        }
    }

    private func card(_ mode: MacSongs, line: String, symbol: String) -> some View {
        let selected = model.settings.macSongs == mode
        return Button {
            Haptics.tick()
            model.settings.macSongs = mode
        } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .frame(width: 40, height: 40)
                    .background(Theme.fill, in: .rect(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(mode.name)
                        .font(Theme.font(17, .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(line)
                        .font(Theme.font(14))
                        .foregroundStyle(Theme.muted.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(selected ? Theme.honeyText : Theme.muted.opacity(0.35))
            }
            .padding(14)
            .background(Theme.card, in: .rect(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(selected ? SongsPalette.honey : Theme.cardLine, lineWidth: selected ? 2 : 0.5)
            }
            .contentShape(.rect)
        }
        .buttonStyle(SongsPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("setup-mac-songs.\(mode.rawValue)")
        .animation(.easeOut(duration: 0.2), value: selected)
    }
}

/// The segmented Download or Stream of Settings and Help.
struct MacSongsPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        LabeledContent("Playback") {
            Picker("Playback", selection: $settings.macSongs) {
                ForEach(MacSongs.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("mac-songs-picker")
        }
    }
}
