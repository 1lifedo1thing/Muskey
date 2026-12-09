import Accelerate
import Foundation

// The recording screen's projects on disk: one folder per recording in Application Support/Recording Projects, with
// project.json and the raw clips that its lanes are made of. The folder stays out of Documents, which the songs face
// lists; only Save writes a song file there.

/// One stretch of recorded audio in a lane: frames of a raw Float32 mono file in the project folder, placed on the
/// recording's timeline. A clip recorded later covers the clips under it, which is how Replace and takes work.
struct ProjectClip: Codable, Equatable, Sendable {
    var id: UUID
    /// The raw file in the project folder, written as the microphone delivered it.
    var file: String
    /// Where the clip's first frame sits on the timeline.
    var start: Int64
    /// Frames of the file before the clip's first frame. Save keeps only the parts that are heard, so a clip can be
    /// the middle of a file.
    var offset: Int64 = 0
    var frames: Int64
    /// The take group of a recording over a loop, and the clip's index in it.
    var takes: UUID?
    var take: Int?
    /// Recorded since the recording was opened.
    var fresh = false
    /// Still being recorded. A crash leaves the file longer than `frames`, and the next launch adopts its length.
    var open = false

    var end: Int64 { start + frames }
}

struct ProjectLane: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var volume: Float = 1
    /// In the order they were recorded: a later clip covers what an earlier one has at the same time.
    var clips: [ProjectClip] = []
    /// Taps and edge drags on the lane's waveform, in the recording's time, applied in order over the parts that the
    /// lane keeps by what was heard (`RecordingAnalysis.edits`). Nil in projects made before the sound kinds.
    var edits: [RecordingAnalysis.Edit]?
}

/// Takes recorded over a loop, one clip per pass. Only the chosen one is heard.
struct ProjectTakes: Codable, Equatable, Sendable {
    var id: UUID
    var lane: UUID
    var start: Int64
    var end: Int64
    var count: Int
    var chosen: Int
}

/// What Discard brings back: everything that the recording screen changes.
struct ProjectState: Codable, Equatable, Sendable {
    var lanes: [ProjectLane] = []
    var takes: [ProjectTakes] = []
    var selectedLane: UUID?
    var loop: ClosedRange<Double>?
    var trim: ClosedRange<Double>?
    var key: String?
    var bpm: Double?
    /// Seconds that the sound classifier heard as music while recording. The key and tempo are read from the mix only
    /// once there was enough music, so a spoken note doesn't get a key.
    var musicSeconds: Double = 0
    /// How readily silence, noise and speech are heard in every lane. Nil in projects made before the sound kinds,
    /// which take the last recording's.
    var sensitivity: RecordingSensitivity?
}

/// A part of a clip that is heard.
struct LanePiece: Equatable, Sendable {
    var clip: UUID
    var file: String
    var start: Int64
    /// Frames of the file before the piece's first frame.
    var offset: Int64
    var frames: Int64
    var fresh: Bool

    var end: Int64 { start + frames }
}

/// Where a recording goes, as `record()` decided it from the playhead, the mode and the loop.
struct RecordPlan: Equatable, Sendable {
    var lane: UUID
    /// The lane was made for this recording (First take or an overdub), so it goes away when nothing gets recorded.
    var newLane: Bool
    /// The first frame recorded.
    var start: Int64
    /// Frames played before `start`.
    var preRoll: Int64
    var loop: Range<Int64>?
    var takes: UUID?
    /// Earlier audio plays while recording, so the recording is moved earlier by the input and output latency.
    var alongside: Bool
}

extension ProjectState {
    /// A clip is heard unless it is a take that isn't chosen.
    func heard(_ clip: ProjectClip) -> Bool {
        guard let group = clip.takes, let takes = takes.first(where: { $0.id == group }) else { return true }
        return clip.take == takes.chosen
    }

    /// The parts of a lane that are heard, sorted by time. `live` is a clip being recorded, drawn over the others.
    func pieces(of lane: ProjectLane, live: ProjectClip? = nil) -> [LanePiece] {
        var pieces: [LanePiece] = []
        for clip in lane.clips + (live.map { [$0] } ?? []) where clip.frames > 0 && heard(clip) {
            pieces = Self.overlay(pieces, LanePiece(clip: clip.id, file: clip.file, start: clip.start, offset: clip.offset,
                                                    frames: clip.frames, fresh: clip.fresh))
        }
        return pieces.sorted { $0.start < $1.start }
    }

    /// The pieces with `top` placed over them: what they have under it is cut out.
    static func overlay(_ pieces: [LanePiece], _ top: LanePiece) -> [LanePiece] {
        var out: [LanePiece] = []
        for piece in pieces {
            if piece.end <= top.start || piece.start >= top.end {
                out.append(piece)
                continue
            }
            if piece.start < top.start {
                var left = piece
                left.frames = top.start - piece.start
                out.append(left)
            }
            if piece.end > top.end {
                var right = piece
                let cut = top.end - piece.start
                right.start = top.end
                right.offset += cut
                right.frames = piece.end - top.end
                out.append(right)
            }
        }
        out.append(top)
        return out
    }

    /// The frame after the last one heard in any lane.
    func endFrame(live: (lane: UUID, clip: ProjectClip)? = nil) -> Int64 {
        lanes.map { lane in pieces(of: lane, live: live?.lane == lane.id ? live?.clip : nil).map(\.end).max() ?? 0 }.max() ?? 0
    }

    func lane(_ id: UUID) -> Int? { lanes.firstIndex { $0.id == id } }

    /// "Overdub 3" after "Overdub 2", also when an earlier overdub was deleted, so two lanes never share a name.
    var nextOverdubName: String {
        let numbers = lanes.compactMap { lane -> Int? in
            guard lane.name.hasPrefix("Overdub ") else { return nil }
            return Int(lane.name.dropFirst(8))
        }
        return "Overdub \((numbers.max() ?? 0) + 1)"
    }

    /// Decides where a recording that starts at `position` goes, and adds the lane or the take group that it needs.
    mutating func plan(at position: Double, mode: StudioMode, loop: ClosedRange<Double>?, preRoll: Double, rate: Double) -> RecordPlan {
        let end = endFrame()
        let loopFrames = loop.map { Int64(($0.lowerBound * rate).rounded()) ..< Int64(($0.upperBound * rate).rounded()) }
        var start = loopFrames?.lowerBound ?? Int64((max(0, position) * rate).rounded())
        // Within 50 ms of the end counts as the end, as the playhead rarely sits on its last frame.
        let atEnd = loopFrames == nil && start >= end - Int64(rate * 0.05)
        let lane: UUID
        var newLane = false
        if lanes.isEmpty {
            lane = UUID()
            lanes.append(ProjectLane(id: lane, name: "First take"))
            newLane = true
            if loopFrames == nil { start = 0 }
        } else if atEnd {
            lane = selectedLane.flatMap { self.lane($0) != nil ? $0 : nil } ?? lanes[0].id
            start = end
        } else if mode == .overdub {
            lane = UUID()
            lanes.append(ProjectLane(id: lane, name: nextOverdubName))
            newLane = true
        } else {
            lane = selectedLane.flatMap { self.lane($0) != nil ? $0 : nil } ?? lanes[0].id
        }
        if selectedLane == nil || self.lane(selectedLane!) == nil { selectedLane = lanes[0].id }
        let alongside = !atEnd && end > 0
        var takesID: UUID?
        if let loopFrames, loopFrames.count > 0 {
            let group = ProjectTakes(id: UUID(), lane: lane, start: loopFrames.lowerBound, end: loopFrames.upperBound, count: 1, chosen: 0)
            takes.append(group)
            takesID = group.id
        }
        let pre = alongside ? min(Int64((max(0, preRoll) * rate).rounded()), start) : 0
        return RecordPlan(lane: lane, newLane: newLane, start: start, preRoll: pre, loop: loopFrames.flatMap { $0.count > 0 ? $0 : nil },
                          takes: takesID, alongside: alongside)
    }

    /// What Save keeps: the parts that are heard, as plain clips. Takes that weren't chosen and audio that Replace
    /// recorded over are dropped, and so are lanes left with nothing.
    mutating func compact() {
        for i in lanes.indices {
            let pieces = pieces(of: lanes[i])
            var used = Set<UUID>()
            lanes[i].clips = pieces.map { piece in
                // A clip split in two by a later one becomes two clips, the second with an id of its own.
                let id = used.contains(piece.clip) ? UUID() : piece.clip
                used.insert(id)
                return ProjectClip(id: id, file: piece.file, start: piece.start, offset: piece.offset, frames: piece.frames)
            }
        }
        lanes.removeAll { $0.clips.isEmpty }
        takes = []
        if let selected = selectedLane, lane(selected) == nil { selectedLane = lanes.first?.id }
    }

    /// Clears the red of the parts recorded since the recording was opened.
    mutating func clearFresh() {
        for i in lanes.indices {
            for j in lanes[i].clips.indices { lanes[i].clips[j].fresh = false }
        }
    }

    var files: Set<String> { Set(lanes.flatMap { $0.clips.map(\.file) }) }
}

/// project.json
struct RecordingProjectFile: Codable, Equatable, Sendable {
    var version = 1
    var id: UUID
    /// Frames per second of every clip.
    var rate: Double
    /// N of "Recording N", the name suggested while no key and tempo are known.
    var number: Int
    var created = Date()
    /// When it was last recorded or saved.
    var modified = Date()
    /// The name of the last save.
    var name: String?
    /// The file of the last save, in Muskey/Recordings.
    var savedFile: String?
    var unsaved = true
    var state = ProjectState()
    /// The state at the last save, which Discard brings back.
    var saved: ProjectState?
    /// The small waveform of the list's row.
    var rowPeaks: [Float]?

    static let fileName = "project.json"

    static func load(_ folder: URL) -> RecordingProjectFile? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(Self.self, from: data)
    }

    func write(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(self).write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
    }

    /// The name that Save suggests: the key and tempo heard ("A minor · 92 BPM"), or "Recording 4".
    var suggestedName: String {
        var parts: [String] = []
        if let key = state.key, let music = MusicKey(key) { parts.append(music.longName) }
        if let bpm = state.bpm, bpm > 0 { parts.append("\(Int(bpm.rounded())) BPM") }
        return parts.isEmpty ? "Recording \(number)" : parts.joined(separator: " · ")
    }

    /// Clips that were being recorded when the app stopped take the length of their files, which hold everything up to
    /// the last two seconds before the crash. Returns whether anything changed.
    mutating func recover(in folder: URL) -> Bool {
        var changed = false
        for i in state.lanes.indices {
            for j in state.lanes[i].clips.indices where state.lanes[i].clips[j].open {
                let clip = state.lanes[i].clips[j]
                let size = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(clip.file).path)[.size] as? Int) ?? 0
                let frames = max(0, Int64(size / 4) - clip.offset)
                state.lanes[i].clips[j].frames = max(clip.frames, frames)
                state.lanes[i].clips[j].open = false
                changed = true
            }
            state.lanes[i].clips.removeAll { $0.frames <= 0 }
        }
        if changed {
            state.lanes.removeAll { $0.clips.isEmpty }
            state.takes.removeAll { group in !state.lanes.contains { $0.clips.contains { $0.takes == group.id } } }
            unsaved = true
        }
        return changed
    }
}

/// The folders of the recording screen.
struct StudioFolders: Sendable {
    /// Application Support/Recording Projects
    var projects: URL
    /// Muskey/Recordings in Documents, where Save writes the songs.
    var recordings: URL

    static var live: StudioFolders {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return StudioFolders(projects: support.appendingPathComponent("Recording Projects"), recordings: MicRecordingSession.folder)
    }

    func project(_ id: UUID) -> URL { projects.appendingPathComponent(id.uuidString) }
    /// Deleted recordings wait here for Undo, until the next delete, the screen closing or the next launch.
    var trash: URL { projects.appendingPathComponent(".trash") }

    /// The saved songs are in the library: the Recordings folder of the iPhone's Muskey folder.
    var inLibrary: Bool {
        recordings.standardizedFileURL.path == Self.documents.appendingPathComponent("Recordings").standardizedFileURL.path
    }

    /// The iPhone's Muskey folder, as `Library.folder`, which the main actor owns.
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// The id of a saved recording in the library and in `SongAnalysisStore`, as the Mac's microphone recording
    /// stores it.
    static func analysisID(_ file: URL) -> String {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int).map { Int64($0) } ?? 0
        return "local:Recordings/\(file.lastPathComponent)|\(size)"
    }
}

/// Peaks kept for the waveforms: the loudest sample of every 10 ms of a clip file.
enum StudioPeaks {
    static let perSecond = 100.0

    static func binFrames(_ rate: Double) -> Int { max(1, Int((rate / perSecond).rounded())) }

    static func url(_ clipFile: URL) -> URL { clipFile.deletingPathExtension().appendingPathExtension("peaks") }

    static func write(_ peaks: [Float], for clipFile: URL) {
        let data = peaks.withUnsafeBufferPointer { Data(buffer: $0) }
        try? data.write(to: url(clipFile), options: .atomic)
    }

    /// The peaks saved next to a clip, or read again from its samples when they are missing or too short.
    static func read(for clipFile: URL, rate: Double) -> [Float] {
        let binFrames = binFrames(rate)
        let size = (try? FileManager.default.attributesOfItem(atPath: clipFile.path)[.size] as? Int) ?? 0
        let needed = (size / 4 + binFrames - 1) / binFrames
        if let data = try? Data(contentsOf: url(clipFile)), data.count / 4 >= needed {
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        guard let clip = ClipData(url: clipFile), let samples = clip.samples else { return [] }
        let peaks = compute(samples, count: Int(clip.frames), binFrames: binFrames)
        write(peaks, for: clipFile)
        return peaks
    }

    static func compute(_ samples: UnsafePointer<Float>, count: Int, binFrames: Int) -> [Float] {
        var peaks = [Float](repeating: 0, count: (count + binFrames - 1) / binFrames)
        for b in peaks.indices {
            let lower = b * binFrames, upper = min(count, lower + binFrames)
            var peak: Float = 0
            vDSP_maxmgv(samples + lower, 1, &peak, vDSP_Length(upper - lower))
            peaks[b] = peak
        }
        return peaks
    }

    /// A peak from 0 to 1 on a scale of decibels from −48 dBFS, so quiet parts still show.
    static func level(_ peak: Float) -> Float {
        guard peak > 0 else { return 0 }
        return max(0, min(1, (20 * log10(peak) + 48) / 48))
    }
}
