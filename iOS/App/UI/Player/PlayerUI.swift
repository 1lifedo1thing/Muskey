import SwiftUI
import UIKit

/// State of the player face that only the screen needs: how the ring names its keys, the spin of the record, Share,
/// the dock, Transcribe and the notes. The song's own state lives in `Player`.
@MainActor @Observable
final class PlayerUI {
    /// The ring shows the relatives of its keys, after a flick.
    var ringRelatives = false
    /// The key that plays is named in the other mode, since it was picked while the ring showed the relatives. The
    /// notes are the same; only the name changes.
    var relative = false
    /// The turn of the record, kept across pauses.
    var spin = RecordSpin()
    /// A finger is on the record, which dims and blurs the cover more.
    var hot = false
    var share: ShareState = .idle
    /// How far the dock is open, from 0 for the floating transport to 1 for the sheet of tempo and instruments.
    var dock: CGFloat = 0
    var transcribe: TranscribeState = .idle
    @ObservationIgnored var transcribeTask: Task<Void, Never>?
    /// Transcribed notes, shown in place of the record.
    var notes: NotesSheet?
    /// The waveform's bars, zoom and touches.
    let wave = WaveModel()
    var cover: UIImage?
    var glow: (vivid: Color, average: Color)?
    /// Which way the finger went on the last swipe between the record and the lyrics: -1 left, 1 right. The face that
    /// leaves goes that way and the other one comes in from the opposite side, as a page that the finger pushes.
    var slide: CGFloat = -1
    /// The lyrics fill the room of the disc in a rectangle, without the ring, after a pinch out on the lyrics face.
    var lyricsFull = false
    /// The scale of a pinch on the lyrics while it lasts: above 1 the lyrics on the disc grow towards the full screen,
    /// below 1 the full screen lyrics shrink back towards the disc.
    var pinch: CGFloat = 1
    /// When a pinch last moved, so that the ring and the swipe on the lyrics ignore the fingers of a pinch.
    @ObservationIgnored var lastPinch: Date?
    /// Settings that screenshots and UI tests freeze in place (see PlayerTestHooks).
    @ObservationIgnored var frozenShare = false

    // MARK: Record and lyrics

    /// Shows the record or the lyrics, sliding the way the finger went. The direction is set a moment before the face
    /// changes, so that the face that leaves already carries the new direction when it is removed.
    func showDiscFace(_ face: DiscFace, of model: AppModel, finger direction: CGFloat? = nil) {
        guard model.discFace != face else { return }
        // Without a loaded song there are no lyrics to show.
        if face == .lyrics, model.player.song == nil { return }
        Haptics.tick()
        guard let direction, direction != slide else {
            model.discFace = face
            return
        }
        slide = direction
        Task { @MainActor in model.discFace = face }
    }

    // MARK: Full screen lyrics

    /// A finger of a pinch is down, or was lifted a moment ago.
    var pinching: Bool { lastPinch.map { Date().timeIntervalSince($0) < 0.6 } ?? false }

    /// Follows a pinch on the lyrics, without animation, as the fingers move.
    func pinchChanged(_ scale: CGFloat) {
        lastPinch = .now
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { pinch = scale }
    }

    /// Ends a pinch: far or fast enough, it opens or closes the full screen lyrics, and otherwise they spring back.
    func pinchEnded(_ scale: CGFloat, velocity: CGFloat) {
        lastPinch = .now
        let opening = !lyricsFull && (scale > 1.15 || (scale > 1.03 && velocity > 0.8))
        let closing = lyricsFull && (scale < 0.88 || (scale < 0.97 && velocity < -0.8))
        if opening || closing {
            setLyricsFull(opening)
        } else {
            withAnimation(.spring(duration: 0.35, bounce: 0.15)) { pinch = 1 }
        }
    }

    func setLyricsFull(_ full: Bool) {
        Haptics.flip()
        withAnimation(.spring(duration: 0.42, bounce: 0.12)) {
            lyricsFull = full
            pinch = 1
        }
    }

    // MARK: Tracks

    /// Turns the disc over to the songs of the album, artist or list that the song plays from, or back to the record.
    /// An empty list leaves the record in place.
    func showTracks(_ shown: Bool, of model: AppModel) {
        guard (model.discFace == .tracks) != shown else { return }
        if shown, !TrackListDisc.hasSongs(in: model) { return }
        Haptics.flip()
        withAnimation(.spring(duration: 0.3, bounce: 0)) { model.discFace = shown ? .tracks : .record }
    }

    /// A new song starts with the ring in the song's own mode, the record and no notes.
    func songChanged() {
        ringRelatives = false
        relative = false
        notes = nil
        transcribeTask?.cancel()
        transcribe = .idle
        if !frozenShare { share = .idle }
    }
}

enum ShareState: Equatable {
    case idle
    case rendering(Double)
    case failed
}

enum TranscribeState: Equatable {
    case idle
    case working(Double)
    /// Waiting for the instruments to be separated, with how much of the song is.
    case separating(Double)
    /// Waiting for the Notes model to download.
    case downloading(Double)
    case failed(TranscribeFailure)

    /// Transcribe runs or waits for what it needs, and a tap stops it.
    var busy: Bool {
        switch self {
        case .working, .separating, .downloading: true
        case .idle, .failed: false
        }
    }
}

/// Why Transcribe stopped, shown in a red pill on its button with the action that recovers from it.
enum TranscribeFailure: Equatable {
    case modelMissing
    case notSeparated
    case notCopied
    case downloadFailed
    /// Any other error, by its text.
    case other(String)

    var text: String {
        switch self {
        case .modelMissing: "Notes model missing"
        case .notSeparated: "Not separated"
        case .notCopied: "Not copied yet"
        case .downloadFailed: "Download failed"
        case let .other(message): message
        }
    }

    /// The button beside the pill, nil when nothing on the iPhone recovers from it.
    var action: String? {
        switch self {
        case .modelMissing: "Download"
        case .notCopied: nil
        case .notSeparated, .downloadFailed, .other: "Retry"
        }
    }
}

/// The notes of one instrument, which take the record's place.
struct NotesSheet: Equatable {
    var stem: Stem
    var notes: [Note]
}

/// The record's angle: it turns once every 7 seconds while the song plays (faster or slower with the tempo), keeps its
/// angle through a pause, and spins back with the backspin of a rewind.
struct RecordSpin {
    var base: Double = 0
    var since: Date?
    var rate: Double = 1
    var backAt: Date?

    static let backspinTurn = 468.0
    static let backspinDuration = 0.9
    /// The backspin starts fast and slows to a stop, like the web remote's `cubic-bezier(0.12, 0.8, 0.3, 1)`.
    static let backspinCurve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.12, y: 0.8), endControlPoint: UnitPoint(x: 0.3, y: 1))

    private func turned(at date: Date) -> Double {
        base + (since.map { date.timeIntervalSince($0) * 360 / 7 * rate } ?? 0)
    }

    func angle(at date: Date) -> Double {
        var angle = turned(at: date)
        if let backAt {
            let t = min(1, max(0, date.timeIntervalSince(backAt) / Self.backspinDuration))
            angle -= Self.backspinTurn * Self.backspinCurve.value(at: t)
        }
        return angle
    }

    func backspinning(at date: Date) -> Bool {
        backAt.map { date.timeIntervalSince($0) < Self.backspinDuration } ?? false
    }

    mutating func set(playing: Bool, rate: Double, at date: Date = .now) {
        base = turned(at: date)
        since = playing ? date : nil
        self.rate = rate
    }

    mutating func backspin(at date: Date = .now) {
        if let backAt {
            let t = min(1, max(0, date.timeIntervalSince(backAt) / Self.backspinDuration))
            base -= Self.backspinTurn * Self.backspinCurve.value(at: t)
        }
        backAt = date
    }
}
