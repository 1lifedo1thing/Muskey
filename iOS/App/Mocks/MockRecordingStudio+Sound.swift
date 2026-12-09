import Foundation

// The sound kinds of the recording screen: nothing is heard yet, and taps on the waveform change nothing.
extension MockRecordingStudio {
    func analysis(of _: UUID) -> RecordingAnalysis? { nil }
    func togglePart(of _: UUID, at _: TimeInterval) {}
    func moveEdge(of _: UUID, part _: ClosedRange<TimeInterval>, start _: Bool, to _: TimeInterval) {}
    var sensitivity: RecordingSensitivity {
        get { RecordingSensitivity() }
        set {}
    }
    var hearing: SoundKind? { nil }
    var marks: [SoundKind: Double] { [:] }
    var kept: [ClosedRange<TimeInterval>] { [] }
}
