import Foundation

extension LiveServices {
    /// Placeholder until the real engine lands: the mock engine keeps the UI usable.
    static func engine() -> AudioEngine { MockEngine() }
    static func analyzer() -> SongAnalyzer? { nil }
    static func recorder() -> MicRecorder? { nil }
}
