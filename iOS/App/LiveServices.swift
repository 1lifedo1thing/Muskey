import Foundation

/// The real parts of the app. Each part's factory lives with the part: `LiveServices.engine()` and `.analyzer()` in
/// Engine/, `.mac()` in App/Mac/, `.lyrics()` in App/Lyrics/.
@MainActor
enum LiveServices {}
