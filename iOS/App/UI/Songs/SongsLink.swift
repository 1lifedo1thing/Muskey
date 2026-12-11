import SwiftUI
import UIKit

/// The covers of links' songs and lists, loaded from their addresses once and kept while the app runs.
@MainActor
final class LinkCovers {
    static let shared = LinkCovers()
    private let cache = NSCache<NSString, UIImage>()
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()

    func image(_ address: String?) async -> UIImage? {
        guard let address, let url = URL(string: address) else { return nil }
        if let kept = cache.object(forKey: address as NSString) { return kept }
        guard let (data, _) = try? await session.data(from: url), data.count < 10_000_000, let image = UIImage(data: data) else { return nil }
        let thumbnail = await image.byPreparingThumbnail(ofSize: CGSize(width: 240, height: 240 * image.size.height / max(1, image.size.width))) ?? image
        cache.setObject(thumbnail, forKey: address as NSString)
        return thumbnail
    }

    func cached(_ address: String?) -> UIImage? {
        address.flatMap { cache.object(forKey: $0 as NSString) }
    }
}

/// The cover of a link's song or list, or the empty cover of the library's songs while it loads or when it has none.
struct SongsLinkCover: View {
    let address: String?
    var size: CGFloat = 44
    var radius: CGFloat = 10
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image = image ?? LinkCovers.shared.cached(address) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Theme.fill
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(Theme.muted.opacity(0.55))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: radius, style: .continuous))
        .task(id: address) { image = await LinkCovers.shared.image(address) }
        .accessibilityHidden(true)
    }
}

/// The rows of a link in the search bar: the link row while the Mac or the iPhone reads it or after a failed read,
/// then the song, or the list with Play all and its songs. The iPhone reads and downloads links while no Mac answers.
/// Without a paired Mac and without yt-dlp on the iPhone, the link row pairs one.
struct SongsLinkSections: View {
    let url: URL
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = state.version
        let downloader = state.linkDownloader
        // A Spotify link is read through Noiseblend, so its songs show without a Mac too.
        if downloader != nil || LinkFinder.isSpotify(url) {
            switch state.lookup {
            case let .ready(details):
                if downloader == nil, model.mac != nil {
                    Section {
                        SongsLinkPairRow(url: url, state: state)
                    }
                }
                Section {
                    if let song = details.song {
                        SongsLinkEntryRow(entry: song, details: details, pasted: url, state: state)
                    } else {
                        SongsLinkListHeader(url: url, details: details, state: state)
                        ForEach(Array((details.entries ?? []).enumerated()), id: \.offset) { index, entry in
                            SongsLinkEntryRow(entry: entry, details: details, number: index + 1, list: url, state: state)
                        }
                    }
                } header: {
                    SongsHeader(details.site)
                }
            case let read:
                Section {
                    SongsLinkRow(url: url, downloader: downloader, read: read, state: state)
                }
            }
        } else if model.mac != nil {
            Section {
                SongsLinkPairRow(url: url, state: state)
            }
        }
    }
}

/// A row's fill while its song downloads, as the web remote's `.working`, and its red tint after a failure.
private struct SongsLinkFill: View {
    let progress: Double?
    let failed: Bool

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                failed ? Theme.redTint.opacity(0.4) : Theme.card
                if let progress {
                    Theme.honeyTint.frame(width: proxy.size.width * progress)
                        .animation(.linear(duration: 0.2), value: progress)
                }
            }
        }
    }
}

/// The percent of a download, in place of a row's length or button.
private struct SongsLinkProgress: View {
    let progress: Double

    var body: some View {
        Pill(text: "\(Int((progress * 100).rounded()))%", tint: Theme.honeyTint, textColor: Theme.honeyText)
            .accessibilityIdentifier("link-progress")
    }
}

/// Where a song of an album that is being added got to: Waiting, its percent while it downloads (Slow when it hasn't
/// moved for a while), Added, In library or Failed. A song that waits after an add stopped shows the part that is kept.
struct SongsAlbumTrackPill: View {
    let track: AlbumTrack

    var body: some View {
        pill
            .animation(.easeOut(duration: 0.2), value: track.state)
            .accessibilityIdentifier("link-track")
    }

    @ViewBuilder private var pill: some View {
        let percent = track.progress.map { "\(Int(($0 * 100).rounded()))%" }
        switch track.state {
        case .waiting:
            Pill(text: percent ?? "Waiting", textColor: Theme.muted)
        case .downloading:
            Pill(text: track.slow == true ? "Slow · \(percent ?? "0%")" : percent ?? "0%", tint: Theme.honeyTint, textColor: Theme.honeyText)
        case .done:
            Pill(text: "Added", tint: Theme.sageTint, textColor: Theme.sageText)
        case .skipped:
            Pill(text: "In library")
        case .failed:
            Pill(text: "Failed", tint: Theme.redTint, textColor: Theme.redText)
        }
    }
}

/// "Download on Studio Mac" or "Download on iPhone", while the link is read and after a read that failed: the Mac or
/// the iPhone downloads the link as it is, and it plays. A failed read or download turns the row red, with Retry and
/// an ✕.
private struct SongsLinkRow: View {
    let url: URL
    /// The Mac or the iPhone that downloads the link, or nil for a Spotify link read without either.
    let downloader: String?
    let read: LinkLookup?
    let state: SongsState

    var body: some View {
        let job = state.link?.url == url ? state.link : nil
        let downloadFailed = job?.failed == true
        let readFailure: SongsFailure? = if case let .failed(failure) = read { failure } else { nil }
        let failure = downloadFailed ? SongsFailure.downloadFailed : readFailure
        let reading = read == nil || read == .reading
        HStack(spacing: 8) {
            Button { state.download(url) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(failure != nil ? Theme.failedText : Theme.honeyText)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(downloader.map { "Download on \($0)" } ?? "Spotify")
                            .font(Theme.font(16, .semibold))
                            .foregroundStyle(failure != nil ? Theme.failedText : Theme.ink)
                            .lineLimit(2)
                        // The red pill takes the site's place, so the title keeps its width beside Retry and the ✕.
                        if let failure {
                            Pill(text: failure.text, tint: Theme.redTint, textColor: Theme.redText)
                                .accessibilityIdentifier("link-failure")
                        } else {
                            Text(url.host() ?? url.absoluteString)
                                .font(Theme.font(14))
                                .foregroundStyle(Theme.muted.opacity(0.8))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    if let progress = job?.progress {
                        SongsLinkProgress(progress: progress)
                    } else if reading, failure == nil {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Reading")
                            .accessibilityIdentifier("link-reading")
                    }
                }
                .frame(minHeight: 48)
            }
            .buttonStyle(SongsPressStyle())
            // A Spotify link downloads from the YouTube search that is found for it, once the link is read.
            .disabled(downloader == nil || job != nil || failure != nil || (reading && LinkFinder.isSpotify(url)))
            .accessibilityIdentifier("link-row")
            if let failure {
                if failure != .pairAgain {
                    SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText) {
                        if downloadFailed { state.download(url) } else { state.retryLink() }
                    }
                }
                SongsDismissButton {
                    if downloadFailed { state.link = nil } else { state.dismissLinkFailure() }
                }
            }
        }
        .listRowBackground(SongsLinkFill(progress: job?.progress, failed: failure != nil))
    }
}

/// A song of a link: its cover, or its number in a list, its title, artist and length. A tap downloads it through the
/// Mac or on the iPhone and plays it, with the progress as a fill of the row.
private struct SongsLinkEntryRow: View {
    let entry: MacWire.LinkDetails.Entry
    let details: MacWire.LinkDetails
    var number: Int?
    /// The link in the search bar, for a song link: a download started from the link row before the link was read
    /// goes on here, and the song's own link can differ from it, like a short `youtu.be` link.
    var pasted: URL?
    /// The pasted list that the song is part of, whose Add Album shows each song's progress on its row.
    var list: URL?
    let state: SongsState

    var body: some View {
        let url = URL(string: entry.link)
        let job = state.link.flatMap { $0.url == url || $0.url == pasted ? $0 : nil }
        let failed = job?.failed == true
        let inLibrary = state.librarySong(for: entry)
        let adding = list.flatMap { state.addingAlbum?.url == $0 ? state.addingAlbum : nil }
        let track = number.flatMap { adding?.track(for: entry, at: $0 - 1) }
        let downloading = track?.state == .downloading
        // Without a Mac and without yt-dlp on the iPhone, only the songs that are in the library can play.
        let blocked = !state.canPlay(entry)
        HStack(spacing: 8) {
            Button {
                if let inLibrary { state.playFromLibrary(inLibrary) } else { download() }
            } label: {
                HStack(spacing: 12) {
                    if let number {
                        Text("\(number)")
                            .font(Theme.font(15, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.muted.opacity(0.6))
                            .frame(minWidth: 24)
                    } else {
                        SongsLinkCover(address: entry.cover)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        let title = Text(entry.title)
                            .font(Theme.font(16, .semibold))
                            .foregroundStyle(failed ? Theme.failedText : Theme.ink)
                        // A song of an album has one line, where a title too long for the width scrolls.
                        if number == nil {
                            title.lineLimit(2)
                        } else {
                            Marquee { title }
                        }
                        if failed {
                            Pill(text: SongsFailure.downloadFailed.text, tint: Theme.redTint, textColor: Theme.redText)
                                .accessibilityIdentifier("link-failure")
                        } else if let artist = entry.artist, !artist.isEmpty {
                            Marquee {
                                Text(artist)
                                    .font(Theme.font(14))
                                    .foregroundStyle(Theme.muted.opacity(0.8))
                            }
                        }
                    }
                    Spacer(minLength: 6)
                    if let progress = job?.progress {
                        SongsLinkProgress(progress: progress)
                    } else if !failed, let track, track.state != .skipped || inLibrary == nil {
                        SongsAlbumTrackPill(track: track)
                    } else if !failed, inLibrary != nil {
                        Pill(text: "In library").accessibilityIdentifier("link-in-library")
                    } else if !failed, let duration = entry.duration, duration > 0 {
                        Pill(text: timeText(duration))
                    }
                }
                .frame(minHeight: number == nil ? 52 : 44)
                .opacity(blocked ? 0.45 : 1)
            }
            .buttonStyle(SongsPressStyle())
            // A song that the album downloads now would download a second time.
            .disabled(job != nil || blocked || downloading)
            .accessibilityIdentifier(number == nil ? "link-song" : "link-entry.\(entry.title)")
            if failed {
                SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText) { download() }
                SongsDismissButton { state.link = nil }
            }
        }
        .listRowBackground(SongsLinkFill(progress: job?.progress ?? (downloading ? track?.progress ?? 0 : nil), failed: failed))
    }

    private func download() {
        guard let url = URL(string: entry.link) else { return }
        state.download(url, names: .of(entry, in: details))
    }
}

/// The head of a pasted playlist or album: its cover, name, owner and count, Play all, which plays its first song
/// once it downloads and queues the rest, and Add Album under it for an album or a playlist that the library can keep.
private struct SongsLinkListHeader: View {
    let url: URL
    let details: MacWire.LinkDetails
    let state: SongsState

    var body: some View {
        let job = state.playingAll?.url == url ? state.playingAll : nil
        let failed = job?.failed == true
        let album = state.addingAlbum?.url == url ? state.addingAlbum : nil
        let albumFailed = album?.failed == true
        // The count goes before the album's pill (`3 of 12`, Added) on the right, where the row has room. Beside a
        // button (Add Album, Retry, Resume) it would leave the title no width, so it stays under the artist there.
        let countBeside = album.map { !$0.failed } ?? !state.canAddAlbum(url)
        VStack(alignment: .leading, spacing: 10) {
            // The buttons and the pills stack on the right of the title, where the row has room, and a long name breaks
            // between words in the width that is left.
            HStack(alignment: .top, spacing: Self.coverSpacing) {
                SongsLinkCover(address: details.cover, size: Self.coverSize, radius: 12)
                VStack(alignment: .leading, spacing: 4) {
                    Text(details.title)
                        .font(Theme.font(17, .bold))
                        .foregroundStyle(failed || albumFailed ? Theme.failedText : Theme.ink)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let artist = details.artist, !artist.isEmpty {
                        Marquee {
                            Text(artist)
                                .font(Theme.font(14))
                                .foregroundStyle(Theme.muted.opacity(0.8))
                        }
                    }
                    if !countBeside { countPill }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 8) { buttons(job: job, failed: failed, album: album, countBeside: countBeside) }
                    .fixedSize()
            }
            // What failed goes on its own line under Retry or Resume and the ✕, lined up with them on the right: beside
            // them the pill would break over two lines, and on the left it would sit under the cover, which only takes
            // what fits in its own column.
            if failed {
                Pill(text: SongsFailure.downloadFailed.text, tint: Theme.redTint, textColor: Theme.redText)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityIdentifier("link-failure")
            } else if let album, albumFailed {
                Pill(text: album.failure, tint: Theme.redTint, textColor: Theme.redText)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityIdentifier("link-album-failure")
            }
            // Whether the add keeps going when Muskey leaves the screen, which depends on where it runs. It starts where
            // the title and the artist start, past the cover, and it is dimmer than the artist, since it only says
            // where the work happens.
            // When the line doesn't fit, it breaks at its dot rather than in the middle of `keep Muskey open`.
            if let album, album.running {
                ViewThatFits(in: .horizontal) {
                    placeText(album.placeLine, line: album.placeLine)
                    placeText(album.placeLine.replacingOccurrences(of: " · ", with: "\n"), line: album.placeLine)
                }
                .padding(.leading, Self.coverSize + Self.coverSpacing)
            }
            // A Mac without a synced folder keeps the album in its Downloads folder, which the iPhone doesn't get. The
            // pill goes on its own line under Added, lined up with it on the right, where the Mac's name fits on one
            // line, and not under the cover, which only takes what fits in its own column.
            if let album, album.added, album.status?.synced == false {
                Pill(text: "In Downloads on \(album.mac ?? "the Mac")", tint: Theme.honeyTint, textColor: Theme.honeyText)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityIdentifier("link-album-downloads")
            }
        }
        .padding(.vertical, 6)
        .listRowBackground(SongsLinkFill(progress: job?.progress, failed: failed || albumFailed))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("link-list")
    }

    private static let coverSize: CGFloat = 64
    private static let coverSpacing: CGFloat = 12

    private func placeText(_ text: String, line: String) -> some View {
        Text(text)
            .font(Theme.font(13))
            .foregroundStyle(Theme.muted.opacity(0.5))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(line)
            .accessibilityIdentifier("link-album-place")
    }

    /// Play all, or its progress, or Retry and an ✕ after it failed; then the control for adding the album under it,
    /// with the count of songs before it when the control is a pill.
    @ViewBuilder private func buttons(job: LinkJob?, failed: Bool, album: AlbumAdding?, countBeside: Bool) -> some View {
        HStack(spacing: 8) {
            if failed {
                SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText) { state.playAll(details, from: url) }
                SongsDismissButton { state.playingAll = nil }
            } else if let progress = job?.progress {
                SongsLinkProgress(progress: progress)
            } else {
                SongsCapsuleButton(title: "Play all", systemImage: "play.fill", tint: Theme.honeyTint, textColor: Theme.honeyText) {
                    state.playAll(details, from: url)
                }
                .disabled(!(details.entries ?? []).contains(where: state.canPlay))
                .accessibilityIdentifier("link-play-all")
            }
        }
        if countBeside {
            HStack(spacing: 8) {
                countPill
                albumControl(album)
            }
        } else {
            albumControl(album)
        }
    }

    private var countPill: some View {
        Pill(text: count).accessibilityIdentifier("link-count")
    }

    /// Add Album, then `3 of 12` while the songs download, then Added. A failure gives Retry, which adds the songs
    /// that are still missing, and an ✕.
    @ViewBuilder private func albumControl(_ album: AlbumAdding?) -> some View {
        if let album {
            if album.failed {
                HStack(spacing: 8) {
                    SongsCapsuleButton(title: album.stopped ? "Resume" : "Retry", tint: Theme.redTint, textColor: Theme.redText) {
                        state.addAlbum(details, from: url)
                    }
                    .accessibilityIdentifier(album.stopped ? "link-album-resume" : "link-album-retry")
                    SongsDismissButton { state.dismissAlbum() }
                }
            } else if album.added {
                Pill(text: "Added", tint: Theme.sageTint, textColor: Theme.sageText)
                    .accessibilityIdentifier("link-album-added")
            } else if let count = album.count {
                Pill(text: count, tint: Theme.honeyTint, textColor: Theme.honeyText)
                    .monospacedDigit()
                    .accessibilityLabel("Adding album, \(count)")
                    .accessibilityIdentifier("link-album-progress")
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(height: 30)
                    .accessibilityLabel("Adding album")
                    .accessibilityIdentifier("link-album-progress")
            }
        } else if state.canAddAlbum(url) {
            SongsCapsuleButton(title: "Add Album", systemImage: "plus") { state.addAlbum(details, from: url) }
                .accessibilityIdentifier("link-add-album")
        }
    }

    /// `13 songs`, or `100 of 150 songs` when the site lists only part of the list.
    private var count: String {
        let listed = details.entries?.count ?? 0
        let total = max(details.count ?? listed, listed)
        if total > listed { return "\(spacedCount(listed)) of \(spacedCount(total)) songs" }
        return listed == 1 ? "1 song" : "\(spacedCount(listed)) songs"
    }
}

/// A link in the search bar of an iPhone that no Mac was paired with and that has no yt-dlp, so only a Mac downloads
/// it.
private struct SongsLinkPairRow: View {
    let url: URL
    let state: SongsState

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "link")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.muted.opacity(0.7))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.host() ?? url.absoluteString)
                    .font(Theme.font(16, .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(url.absoluteString)
                    .font(Theme.font(14))
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            SongsCapsuleButton(title: "Pair a Mac", tint: Theme.honeyTint, textColor: Theme.honeyText) { state.showPairing = true }
                .accessibilityIdentifier("link-pair")
        }
        .frame(minHeight: 48)
        .listRowBackground(Theme.card)
    }
}
