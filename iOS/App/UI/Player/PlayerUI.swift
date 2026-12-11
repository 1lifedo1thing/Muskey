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
    /// Transcribe as a pill beside Instruments instead of the wide button under them, once the wide one was seen in
    /// the dock three times. The pill opens the wide button, which then shows until the dock opens again.
    var transcribePill = false
    /// The wide Transcribe button, as long as it isn't a pill or it has progress or a failure to show.
    var transcribeWide: Bool { !transcribePill || transcribe != .idle }
    @ObservationIgnored var transcribeTask: Task<Void, Never>?
    /// Transcribed notes, shown in place of the record.
    var notes: NotesSheet?
    /// The waveform's bars, zoom and touches.
    let wave = WaveModel()
    var cover: UIImage?
    var glow: (vivid: Color, average: Color)?
    /// The last skip made with a swipe or a double tap, while its title and record are still on their way.
    var flight: SkipFlight?
    /// A finger slides the title or the record sideways, and both follow it (`SkipDrag`).
    var drag = SkipDrag()
    /// The distance from the middle of the player face to its edge, where a title and a record that a finger slides
    /// have faded away.
    @ObservationIgnored var reach: CGFloat = 200
    /// A slide past this part of `reach` skips when the finger lifts, unless the finger is on its way back.
    static let skipFade = 0.3
    @ObservationIgnored private var armed = false
    /// A finger slides the record sideways, or it springs back after one, so it is drawn over the ring.
    var recordRaised: Bool { drag.active }
    @ObservationIgnored private var flights = 0
    /// The lyrics fill the room of the disc in a rectangle, without the ring, after a pinch out on the lyrics face.
    var lyricsFull = false
    /// The scale that a pinch shows on the lyrics while it lasts, already held within its limits: above 1 the lyrics on
    /// the disc grow towards the full screen, below 1 the full screen lyrics shrink back towards the disc. Both grow
    /// around the line in the middle, as the zoom between them does (LyricsZoom).
    var pinch: CGFloat = 1
    /// When a pinch last moved, so that the ring and the swipe on the lyrics ignore the fingers of a pinch.
    @ObservationIgnored var lastPinch: Date?
    /// The line of the lyrics at the height where they keep the current line, kept up to date while they scroll. The
    /// zoom between the disc and the full screen is anchored on it.
    @ObservationIgnored var lyricsLine: Int?
    /// When a finger last dragged over the lyrics on the disc. A swipe that sends the lyrics away lifts the finger over
    /// a line, which would otherwise play from that line, or over the credit, which would open its site.
    @ObservationIgnored var lyricsDraggedAt: Date?
    var lyricsJustDragged: Bool { lyricsDraggedAt.map { Date().timeIntervalSince($0) < 0.4 } ?? false }
    /// The line that the lyrics which a zoom brings in open on, until the zoom ends. Lyrics shown any other way open on
    /// the current line.
    @ObservationIgnored var zoomLine: Int?
    @ObservationIgnored private var zoomRun = 0
    /// The square of the lyrics on the disc, in the room that the disc and the full screen lyrics share, where the
    /// zoom between them starts or ends.
    @ObservationIgnored var discLyricsFrame: CGRect?
    /// Where the current line of the lyrics beside the record starts, which the zoom keeps in place, or nil on the disc,
    /// where `LyricsLayout.zoomPoint` finds it.
    @ObservationIgnored var discZoomPoint: CGPoint?
    /// The room that the disc and the full screen lyrics share, as it was last laid out.
    @ObservationIgnored var lyricsRoom: CGSize?
    /// The room of the face that a zoom takes away, as it was when the zoom started. The dock is thinner over the full
    /// screen lyrics, so the room changes as soon as a zoom starts, and the face that leaves keeps its own until the end.
    @ObservationIgnored var leavingRoom: CGSize?
    /// Holds the zoom between the disc and the full screen part of the way, for screenshots (`--zoom-hold`).
    var zoomHold: CGFloat?
    /// Settings that screenshots and UI tests freeze in place (see PlayerTestHooks).
    @ObservationIgnored var frozenShare = false

    // MARK: Record and lyrics

    /// Shows the record or the lyrics. The lyrics come down onto the disc from above and go back up when the record
    /// returns (`HigherPlane`).
    func showDiscFace(_ face: DiscFace, of model: AppModel) {
        guard model.discFace != face else { return }
        // Without a loaded song there are no lyrics to show.
        if face == .lyrics, model.player.song == nil { return }
        Haptics.tick()
        model.discFace = face
    }

    /// A slide down on the record: the lyrics come down onto the disc. Where they show beside the record already, the
    /// slide zooms into the full screen lyrics instead.
    func showLyrics(of model: AppModel, beside: Bool) {
        guard beside else { return showDiscFace(.lyrics, of: model) }
        guard case .ready = model.lyrics, model.discFace == .lyrics, !lyricsFull else { return }
        setLyricsFull(true)
    }

    // MARK: Skips

    /// The title and the record follow a finger that slides either of them sideways. On the last song there is no next
    /// one, so they give only a little to the left. A tick marks the point past which the slide skips, both ways.
    func dragChanged(_ dx: CGFloat, of model: AppModel) {
        let x = dx < 0 && !model.player.hasNext ? dx * 0.25 : dx
        drag = SkipDrag(x: x)
        let arm = SkipDrag.fade(x: x, reach: reach) > Self.skipFade && (x > 0 || model.player.hasNext)
        if arm != armed {
            armed = arm
            Haptics.tick()
        }
    }

    /// Far enough, or flicked fast the way of the skip, a slide skips and the title and the record fly on from where the
    /// finger left them. A finger on its way back towards the middle cancels the skip, and they spring back.
    /// `speed` is the finger's sideways speed when it lifted, in points per second.
    func dragEnded(of model: AppModel, speed: CGFloat) {
        let x = drag.x
        let forward = x < 0
        let towards = forward ? -speed : speed
        let fade = SkipDrag.fade(x: x, reach: reach)
        let felt = armed
        armed = false
        guard model.player.song != nil, !forward || model.player.hasNext, abs(x) > 8,
              (fade > Self.skipFade && towards > -300) || towards > 600
        else {
            springBack()
            return
        }
        // A flick that skips before the tick gets its tap now.
        if !felt { Haptics.tap() }
        skip(forward: forward, of: model, titleFrom: x, recordFrom: x, speed: max(0, towards), fade: fade)
        drag = SkipDrag()
    }

    /// The title and the record spring back to the middle without a bounce.
    func springBack() {
        armed = false
        guard drag.x != 0 else { return }
        let back = (from: drag.x, at: Date.now)
        drag = SkipDrag(x: 0, back: back)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            if drag.back?.at == back.at { drag = SkipDrag() }
        }
    }

    /// Plays the next or the previous song after a swipe or a double tap, and sends the title and the record flying
    /// (see `SkipFlight`). `titleFrom` and `recordFrom` are where the finger left them. Next on the last song does
    /// nothing, so the caller springs back what it dragged.
    /// `speed` is how fast the finger moved the way of the skip when it lifted, in points per second.
    func skip(forward: Bool, of model: AppModel, titleFrom: CGFloat = 0, recordFrom: CGFloat = 0, speed: CGFloat = 0,
              fade: Double = 0) {
        let player = model.player
        guard let song = player.song, !forward || player.hasNext else { return }
        if !UIAccessibility.isReduceMotionEnabled {
            flights += 1
            // Only one skip back, which is as far as anyone sees: older ones had settled by then.
            let before = self.flight.flatMap { $0.settled ? nil : $0 }
            let flight = SkipFlight(
                id: flights, way: forward ? -1 : 1, clock: FlightClock(leaving: SkipFlight.leaving(speed: speed)),
                title: song.title, artist: song.artist, cover: cover, key: player.originalKey, shift: player.semitones,
                titleFrom: titleFrom, recordFrom: recordFrom, speed: speed, fade: fade,
                before: before.map { [$0.alone] } ?? [], beforeAt: before?.clock.elapsed ?? 0
            )
            self.flight = flight
            // Once it settled, the record's timeline can stop again while the song is paused. Frames that came late
            // made it take longer than its duration, so it is checked again until it settled, for a few seconds at most.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(flight.duration))
                for _ in 0 ..< 20 where !flight.settled {
                    try? await Task.sleep(for: .milliseconds(200))
                }
                if self.flight?.id == flight.id { self.flight = nil }
            }
        }
        let clock = UIAccessibility.isReduceMotionEnabled ? nil : flight?.clock
        Task { @MainActor in
            // Opening the next song keeps the main thread busy for a few frames. Started once the old title and record
            // are gone, that pause falls where nothing is on screen to stop, rather than right after the finger lifts
            // (see FlightClock).
            if let clock {
                try? await Task.sleep(for: .seconds(clock.leaving))
                clock.opened = .now
            }
            if forward { await player.next() } else { await player.previous() }
        }
    }

    // MARK: Full screen lyrics

    /// A finger of a pinch is down, or was lifted a moment ago.
    var pinching: Bool { lastPinch.map { Date().timeIntervalSince($0) < 0.6 } ?? false }

    /// Follows a pinch on the lyrics, without animation, as the fingers move. Past the size that the zoom takes the
    /// lyrics to, they grow or shrink much less, so the zoom that follows the fingers never has to undo much of it.
    func pinchChanged(_ scale: CGFloat) {
        lastPinch = .now
        let k = LyricsLayout.zoomScale
        let shown = lyricsFull
            ? max(0.75, scale >= 1 / k ? min(1, scale) : 1 / k - (1 / k - scale) * 0.4)
            : min(1.3, scale <= k ? max(0.92, scale) : k + (scale - k) * 0.4)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { pinch = shown }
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

    /// Zooms into the full screen lyrics or back out to the disc (LyricsZoom), from wherever a pinch left the lyrics.
    /// The zoom eases in and out, fastest in the middle where its blur is strongest, and never bounces, since a bounce
    /// would zoom past the line and back.
    func setLyricsFull(_ full: Bool) {
        Haptics.flip()
        zoomLine = lyricsLine
        leavingRoom = lyricsRoom
        zoomRun += 1
        let run = zoomRun
        withAnimation(.timingCurve(0.42, 0, 0.2, 1, duration: 0.52)) {
            lyricsFull = full
            pinch = 1
        } completion: { [weak self] in
            guard let self, self.zoomRun == run else { return }
            self.zoomLine = nil
            self.leavingRoom = nil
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
