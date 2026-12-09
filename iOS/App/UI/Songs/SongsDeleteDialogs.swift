import SwiftUI

extension View {
    /// The dialogs that Delete and Remove ask first, over the songs face and the folders open on it. While a sheet
    /// covers the face, the sheet asks them instead, since only the view on top can show a dialog.
    func songsDeleteDialogs(state: SongsState, active: Bool = true) -> some View {
        modifier(SongsDeleteDialogs(state: state, active: active))
    }
}

extension SongsState {
    /// The words under the Remove dialog's title.
    static func unshareMessage(count: Int, mac: String) -> String {
        "\(mac) stops sharing this folder. Its \(count == 1 ? "1 song stays" : "\(spacedCount(count)) songs stay") on \(mac)."
    }
}

/// Delete names the count and the places in its dialog, and its button names what goes. Remove says that the files
/// stay on the Mac.
private struct SongsDeleteDialogs: ViewModifier {
    let state: SongsState
    let active: Bool

    private var deleteShown: Binding<Bool> {
        Binding(get: { active && state.pendingDelete != nil }, set: { if !$0 { state.pendingDelete = nil } })
    }

    private var unshareShown: Binding<Bool> {
        Binding(get: { active && state.pendingUnshare != nil }, set: { if !$0 { state.pendingUnshare = nil } })
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(state.pendingDelete.map { "Delete “\($0.name)”?" } ?? "", isPresented: deleteShown,
                                titleVisibility: .visible, presenting: state.pendingDelete) { pending in
                Button(SongsState.deleteButton(count: pending.songs.count), role: .destructive) { state.delete(pending) }
                    .accessibilityIdentifier("delete-confirm")
                Button("Cancel", role: .cancel) {}
            } message: { pending in
                let places = state.places(of: pending.songs)
                Text(SongsState.deleteMessage(count: pending.songs.count, iPhone: places.iPhone, mac: places.mac))
            }
            .confirmationDialog(state.pendingUnshare.map { "Remove “\($0.root)”?" } ?? "", isPresented: unshareShown,
                                titleVisibility: .visible, presenting: state.pendingUnshare) { pending in
                Button("Remove Folder", role: .destructive) { state.unshare(pending) }
                    .accessibilityIdentifier("remove-confirm")
                Button("Cancel", role: .cancel) {}
            } message: { pending in
                Text(SongsState.unshareMessage(count: pending.count, mac: state.macName(pending.macID) ?? "The Mac"))
            }
    }
}
