import Foundation
import Observation

/// Calls `onChange` on the main actor after any observable property that `read` touched changes, again and again
/// until cancelled. `AppModel.observers` only fire for player changes, and the library, the settings and the lyrics
/// change without one.
@MainActor
final class ChangeWatcher {
    private var active = true
    private let read: @MainActor () -> Void
    private let onChange: @MainActor () -> Void

    init(_ read: @escaping @MainActor () -> Void, onChange: @escaping @MainActor () -> Void) {
        self.read = read
        self.onChange = onChange
        arm()
    }

    private func arm() {
        withObservationTracking { read() } onChange: { [weak self] in
            // The change fires before the new value is stored, so the work runs on the next turn of the main actor.
            Task { @MainActor [weak self] in
                guard let self, self.active else { return }
                self.onChange()
                self.arm()
            }
        }
    }

    func cancel() { active = false }
}
