import Foundation

extension LiveServices {
    static func lyrics() -> LyricsService? { LiveLyricsService() }
    static func models() -> ModelStore? { LiveModelStore.shared }
    static func notes() -> NotesTranscriber? { LiveNotesTranscriber() }
}
