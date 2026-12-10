import SwiftUI
import UIKit

/// Launch arguments that put the player face in one state for UI tests and screenshots. They only work together with
/// `--mock`, so a real launch never reads them.
///
///     --title=below|cover|top|grooves   --page-turn=slide|tilt|zoom|flip   --seek=40   --shift=2   --relatives   --suggest=3   --loop=10-20
///     --repeat   --speed=0.9   --mute=vocals,drums   --solo=vocals   --volume=bass:0.8   --paused   --hot   --keep=key,tempo,instruments
///     --share=0.6   --share-failed   --tracks   --flip=0.4   --activity=copying|failed   --notes   --transcribing=0.4
///     --transcribe-failed=model|separation|copy|download|error   --transcribe-separating=0.4   --skip-buttons=seconds|songs
///     --zoom=3   --loop-start=10   --wave-style=matrix   --wave-fps   --lyrics-unavailable   --lyrics-full   --pinch=1.2   --no-cover   --dock
///     --cover-tone=grey|bright (every mock cover a mid grey or almost white)
///     --lyrics-writing=0.4 (-1 before the progress is known)   --lyrics-write-failed   --mock-write (MockLyrics writes every song by ear)
///     --long-lyrics (the mock lyrics three times over)   --zoom-hold=0.5 (the zoom between the disc and the full screen
///     lyrics held part of the way, with --scenario=lyrics)   --zoom-demo (zooms in and out twice, for a recording)
///     --slide-hold=-120 (the title and the record held where a finger slid them, in points)
@MainActor
enum PlayerTestHooks {
    private static let arguments = ProcessInfo.processInfo.arguments
    static var active: Bool { arguments.contains("--mock") }

    private static func value(_ name: String) -> String? {
        guard active else { return nil }
        return arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
    }

    private static func flag(_ name: String) -> Bool { active && arguments.contains("--\(name)") }

    static func apply(model: AppModel, ui: PlayerUI) async {
        guard active else { return }
        if let place = value("title").flatMap(SongTitlePlace.init(rawValue:)) { model.settings.songTitle = place }
        if let style = value("page-turn").flatMap(PageTurnStyle.init(rawValue:)) { model.settings.pageTurn = style }
        if let pair = value("skip-buttons").flatMap(SkipButtons.init(rawValue:)) { model.settings.skipButtons = pair }

        // The mock song starts in a task of its own, so wait for it before changing it.
        let player = model.player
        for _ in 0 ..< 60 where player.song == nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard player.song != nil else { return }

        if let seconds = value("seek").flatMap(Double.init) { player.seek(to: seconds) }
        if let shift = value("shift").flatMap(Int.init) { player.setSemitones(shift) }
        if flag("relatives") { ui.ringRelatives = true }
        if let loop = value("loop") {
            let ends = loop.split(separator: "-").compactMap { Double($0) }
            if ends.count == 2, ends[0] < ends[1] { player.setLoop(ends[0] ... ends[1]) }
        }
        if flag("repeat") { player.repeatSong = true }
        if let speed = value("speed").flatMap(Double.init) { player.setSpeed(speed) }
        for name in value("mute")?.split(separator: ",") ?? [] {
            if let stem = stem(named: String(name)) { player.setVolume(0, of: stem) }
        }
        for pair in value("volume")?.split(separator: ",") ?? [] {
            let parts = pair.split(separator: ":")
            if parts.count == 2, let stem = stem(named: String(parts[0])), let volume = Float(parts[1]) { player.setVolume(volume, of: stem) }
        }
        if let stem = value("solo").flatMap(stem(named:)) { player.solo(stem) }
        // `--keep=key,tempo,instruments` turns those keep toggles on, after the changes above.
        let keeps = value("keep")?.split(separator: ",") ?? []
        if keeps.contains("key") { player.toggleKeepKey() }
        if keeps.contains("tempo") { player.toggleKeepTempo() }
        if keeps.contains("instruments") { player.toggleKeepInstruments() }
        if flag("paused"), player.isPlaying { player.togglePlay() }
        if flag("hot") { ui.hot = true }
        if let share = value("share").flatMap(Double.init) {
            ui.frozenShare = true
            ui.share = .rendering(share)
        }
        if flag("share-failed") {
            ui.frozenShare = true
            ui.share = .failed
        }
        // The disc turned over to the songs of the album; `--flip=0.4` holds the turn there for a screenshot (DiscFlip).
        if flag("tracks") { model.discFace = .tracks }
        switch value("activity") {
        case "copying": player.setActivity(.init(title: "Copying", progress: 0.4))
        case "failed": player.setActivity(.init(title: player.song?.title ?? "", progress: nil, failed: true))
        default: break
        }
        if let progress = value("transcribing").flatMap(Double.init) { ui.transcribe = .working(progress) }
        if let progress = value("transcribe-separating").flatMap(Double.init) { ui.transcribe = .separating(progress) }
        // `--transcribe-failed=model|separation|copy|download|error`; the bare flag shows the model one.
        switch value("transcribe-failed") ?? (flag("transcribe-failed") ? "model" : nil) {
        case "model": ui.transcribe = .failed(.modelMissing)
        case "separation": ui.transcribe = .failed(.notSeparated)
        case "copy": ui.transcribe = .failed(.notCopied)
        case "download": ui.transcribe = .failed(.downloadFailed)
        case "error": ui.transcribe = .failed(TranscribeButton.failure(for: TranscriptionError(message: "The song can't be decoded.")))
        default: break
        }
        if flag("notes"), let notes = try? await MockNotes().transcribe(URL(filePath: "/dev/null"), stem: .vocals, range: nil, progress: { _ in }) {
            ui.notes = NotesSheet(stem: .vocals, notes: notes)
        }
        if let zoom = value("zoom").flatMap(Double.init) {
            // The waveform loads its bars when it appears, which resets the zoom.
            try? await Task.sleep(for: .milliseconds(400))
            ui.wave.setZoom(zoom, animated: false)
        }
        if let start = value("loop-start").flatMap(Double.init) {
            // A loop started with the Loop button and not ended yet. Loading the bars clears it, as it does the zoom.
            try? await Task.sleep(for: .milliseconds(400))
            ui.wave.loopStart = start
        }
        if flag("dock") { model.dockOpen = true }
        if let scale = value("pinch").flatMap(Double.init) { ui.pinch = scale }
        if flag("lyrics-full") {
            model.discFace = .lyrics
            ui.lyricsFull = true
        }
        if let slide = value("slide-hold").flatMap(Double.init) {
            // After the face has laid out, so that the fade is worked out against its width.
            try? await Task.sleep(for: .milliseconds(300))
            ui.drag = SkipDrag(x: slide)
        }
        if let hold = value("zoom-hold").flatMap(Double.init) {
            model.discFace = .lyrics
            ui.zoomHold = hold
        }
        if flag("zoom-demo") {
            // Zooms into the full screen lyrics and back out, twice, for recordings of the zoom.
            model.discFace = .lyrics
            for _ in 0 ..< 2 {
                try? await Task.sleep(for: .seconds(2.5))
                ui.setLyricsFull(true)
                try? await Task.sleep(for: .seconds(2.5))
                ui.setLyricsFull(false)
            }
        }
        let writing = value("lyrics-writing").flatMap(Double.init)
        if flag("lyrics-unavailable") || flag("lyrics-write-failed") || writing != nil {
            // Mock lyrics answer 200 ms after the song opens, and a busy launch can open it late, so the state is set
            // once they did, within 5 seconds.
            for _ in 0 ..< 50 {
                if model.lyrics != .none, model.lyrics != .loading { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            // A mock write started by `--mock-write` would replace the state.
            model.lyricsWrite?.task.cancel()
            model.lyricsWrite = nil
            model.lyrics = writing.map { .writing($0 < 0 ? nil : $0) } ?? (flag("lyrics-write-failed") ? .writeFailed : .unavailable)
        }
        if let shift = value("suggest").flatMap(Int.init) {
            // My voice works out its suggestion again once a changed key is saved, a second after the change.
            try? await Task.sleep(for: .milliseconds(1500))
            model.suggestedShift = shift
        }
    }

    private static func stem(named name: String) -> Stem? {
        Stem.allCases.first { $0.name.lowercased() == name.lowercased() }
    }

    /// Mocks have no artwork, so each album gets a made-up cover of soft colour fields, for the glow and the label.
    static func mockCover(for song: Song) -> UIImage? {
        guard active, !flag("no-cover") else { return nil }
        if let tone = MockServices.toneCover(side: 600) { return tone }
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in song.albumID.utf8 { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
        let hue = Double(hash % 360)
        let size = CGSize(width: 600, height: 600)
        return UIGraphicsImageRenderer(size: size).image { renderer in
            let context = renderer.cgContext
            let colors = [Theme.oklch(0.42, 0.09, hue).cgColor, Theme.oklch(0.7, 0.12, (hue + 40).truncatingRemainder(dividingBy: 360)).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            Theme.oklch(0.86, 0.1, (hue + 200).truncatingRemainder(dividingBy: 360), 0.75).setFill()
            context.fillEllipse(in: CGRect(x: 330, y: 70, width: 200, height: 200))
            Theme.oklch(0.25, 0.05, hue, 0.55).setFill()
            context.fill(CGRect(x: 0, y: 400, width: size.width, height: 200))
            Theme.oklch(0.95, 0.03, hue, 0.35).setStroke()
            context.setLineWidth(6)
            for i in 0 ..< 5 {
                let y = 430 + CGFloat(i) * 32
                context.move(to: CGPoint(x: 0, y: y))
                context.addCurve(to: CGPoint(x: size.width, y: y - 20), control1: CGPoint(x: 200, y: y - 40), control2: CGPoint(x: 400, y: y + 30))
            }
            context.strokePath()
        }
    }
}
