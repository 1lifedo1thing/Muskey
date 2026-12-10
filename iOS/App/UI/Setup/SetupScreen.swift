import SwiftUI

/// Setup on the first launch: one topic a page, over the whole screen. Mac, then Songs, then Mac songs while a Mac is
/// paired, then Album view. Skip ends it on any page, and it doesn't show again; Settings > Help > Setup has the same
/// topics later.
struct SetupScreen: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: SetupPage = .mac
    /// Which way the pages move: forward slides the next one in from the right.
    @State private var forward = true

    enum SetupPage: String, CaseIterable {
        case mac, songs, macSongs, albums
    }

    /// The pages that show, read with `version` since the Mac isn't observable: Mac songs only with a paired Mac.
    private var pages: [SetupPage] {
        _ = state.version
        return SetupPage.allCases.filter { $0 != .macSongs || paired }
    }

    private var paired: Bool {
        _ = state.version
        return model.mac?.current != nil
    }

    var body: some View {
        let pages = pages
        let index = pages.firstIndex(of: page) ?? 0
        VStack(spacing: 0) {
            topBar(index: index)
            ScrollView {
                content(page)
                    .id(page)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                    .frame(maxWidth: 520, alignment: .leading)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            bottomBar(pages: pages, index: index)
        }
        .background(Theme.background.ignoresSafeArea())
        .tint(Theme.honeyText)
        .onAppear { OrientationLock.hold("setup") }
        .onDisappear { OrientationLock.release("setup") }
        // A test or a screenshot opens a page with `--setup-page=songs|macSongs|albums` (mock launches only).
        .task {
            guard SongsTestProbe.enabled,
                  let name = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--setup-page=") })?.dropFirst(13),
                  let start = SetupPage(rawValue: String(name)) else { return }
            page = start
        }
    }

    // MARK: Bars

    private func topBar(index: Int) -> some View {
        HStack {
            if index > 0 {
                Button {
                    go(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
                .accessibilityIdentifier("setup-back")
            }
            Spacer()
            Button("Skip") { finish() }
                .font(Theme.font(17, .semibold))
                .foregroundStyle(Theme.muted)
                .frame(minHeight: 44)
                .accessibilityIdentifier("setup-skip")
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
    }

    private func bottomBar(pages: [SetupPage], index: Int) -> some View {
        let last = index == pages.count - 1
        let title = last ? "Done" : page == .mac && !paired ? "Continue Without a Mac" : "Continue"
        return VStack(spacing: 16) {
            HStack(spacing: 7) {
                ForEach(pages.indices, id: \.self) { i in
                    Circle()
                        .fill(Theme.ink.opacity(i == index ? 0.75 : 0.18))
                        .frame(width: 7, height: 7)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(index + 1) of \(pages.count)")
            .accessibilityIdentifier("setup-dots")
            Button {
                Haptics.tap()
                if last { finish() } else { go(by: 1) }
            } label: {
                Text(title)
                    .font(Theme.font(17, .semibold))
                    .foregroundStyle(SongsPalette.honeyInk)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(SongsPalette.honey, in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(SongsPressStyle())
            .accessibilityIdentifier("setup-continue")
        }
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: 520)
    }

    private func go(by step: Int) {
        let pages = pages
        guard let index = pages.firstIndex(of: page), pages.indices.contains(index + step) else { return }
        forward = step > 0
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0)) { page = pages[index + step] }
    }

    private func finish() {
        model.settings.setupShown = true
        dismiss()
    }

    // MARK: Pages

    @ViewBuilder private func content(_ page: SetupPage) -> some View {
        switch page {
        case .mac:
            SetupPageLayout(symbol: "laptopcomputer.and.iphone", title: "Muskey on a Mac") {
                SetupMacTopic(state: state)
            }
        case .songs:
            SetupPageLayout(symbol: "folder", title: "Songs") {
                VStack(alignment: .leading, spacing: 10) {
                    SetupHeading("On this iPhone")
                    SetupPhoneTopic()
                }
                if paired {
                    VStack(alignment: .leading, spacing: 10) {
                        SetupHeading("Synced folder")
                        SetupSyncedTopic(state: state)
                    }
                    .padding(.top, 10)
                }
            }
        case .macSongs:
            SetupPageLayout(symbol: "arrow.down.circle", title: "Mac songs") {
                SetupText("Songs in the Mac's Music folders play on this iPhone in one of two ways.")
                SetupMacSongsChoice()
            }
        case .albums:
            SetupPageLayout(symbol: "square.grid.2x2", title: "Album view") {
                AlbumViewTiles(state: state)
                    .padding(.horizontal, -4)
                SetupText(AlbumViewTiles.line(model.settings.albumView))
                    .accessibilityIdentifier("setup-album-view-line")
                SetupText("Settings has every choice of this setup, and Help has the gestures.")
                    .padding(.top, 14)
            }
        }
    }
}

/// A page of Setup: a muted glyph on a faint tile, the title, and the topic under it.
private struct SetupPageLayout<Content: View>: View {
    let symbol: String
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(Theme.muted.opacity(0.75))
                .frame(width: 60, height: 60)
                .background(Theme.fill, in: .rect(cornerRadius: 16, style: .continuous))
                .accessibilityHidden(true)
            Text(title)
                .font(Theme.font(32, .bold))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("setup-title")
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
