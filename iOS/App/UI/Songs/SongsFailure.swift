import Foundation

/// The words of a red pill on the control that was pressed, when the Mac link fails. The errors' own descriptions are
/// sentences for the log, so they never show on screen.
enum SongsFailure: Equatable {
    case notAPairingCode
    case notReachable
    case pairAgain
    case notOnMac
    case downloadFailed
    case didntStart
    /// The Mac needs yt-dlp to read a pasted link.
    case needsDownloader
    /// The Mac read the pasted link, and nothing at it plays.
    case noSongs
    /// The iPhone couldn't reach the site of a pasted link.
    case siteNotReachable
    /// yt-dlp on the iPhone failed to read a pasted link, for a reason that has no pill of its own.
    case readFailed
    /// Full Album found no album on YouTube Music.
    case albumNotFound
    /// The Mac answered Delete or Remove, and didn't do it.
    case deleteFailed
    case removeFailed

    var text: String {
        switch self {
        case .deleteFailed: "Delete failed"
        case .removeFailed: "Remove failed"
        case .notAPairingCode: "Not a pairing code"
        case .notReachable: "Not reachable"
        case .pairAgain: "Pair again"
        case .notOnMac: "Not on the Mac"
        case .downloadFailed: "Download failed"
        case .didntStart: "Didn't start"
        case .needsDownloader: "Needs yt-dlp"
        case .noSongs: "No songs found"
        case .siteNotReachable: "Site not reachable"
        case .readFailed: "Reading failed"
        case .albumNotFound: "Album not found"
        }
    }

    /// The pill for an error of pairing or of a request to the Mac, or nil for one that has no words of its own.
    static func of(_ error: Error) -> SongsFailure? {
        if let failure = error as? MacPairing.Failure, failure == .notAPairingLink { return .notAPairingCode }
        if let failure = error as? MacLink.Failure {
            switch failure {
            case .refused: return .pairAgain
            case .unreachable, .noMac: return .notReachable
            case .gone: return .notOnMac
            case .needsDownloader: return .needsDownloader
            case .noSyncedFolder, .notAMacSong, .mac: return nil
            }
        }
        if let failure = error as? SpotifyLinks.Failure {
            if case .notFound = failure { return .noSongs }
            return .notReachable
        }
        if let failure = error as? YTDLP.Failure {
            switch failure {
            case .unsupported: return .noSongs
            case .network: return .siteNotReachable
            case .failed: return .readFailed
            case .cancelled: return nil
            }
        }
        if error is URLError { return .notReachable }
        return nil
    }
}

/// A keep or a play of a song row that failed: the red pill under the title, and what Retry does again.
struct SongsRowFailure {
    var pill: SongsFailure?
    var retry: (@MainActor () -> Void)?
}
