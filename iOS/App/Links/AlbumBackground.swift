import BackgroundTasks
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "yt-dlp")

/// Keeps an album that the iPhone adds running after the app leaves the screen and while the iPhone is locked, as a
/// continued processing task, which iOS shows with its progress on the Lock Screen and in the Dynamic Island. iOS
/// keeps the whole app running for it, so yt-dlp, the downloads and the writes of the M4A files all go on. A task
/// that iOS refuses (the Simulator has none, and iOS can refuse one on a busy or hot iPhone) leaves the add running
/// only while the app is open, with the half a minute that iOS gives an app after it leaves the screen.
@MainActor
final class AlbumBackground {
    private var task: BGContinuedProcessingTask?
    private var progress: (completed: Int, total: Int, part: Double) = (0, 0, 0)
    private var title: String
    private let onExpire: @MainActor () -> Void
    private var ended = false

    private init(title: String, onExpire: @escaping @MainActor () -> Void) {
        self.title = title
        self.onExpire = onExpire
    }

    /// Prefix of the task identifiers, which Info.plist permits as `com.lowtechguys.Muskey.album.*`.
    static let identifierPrefix = "com.lowtechguys.Muskey.album."

    /// Asks iOS to keep the add running in the background. Nil when iOS refused, and the add then runs while the app is
    /// open. `onExpire` runs when iOS takes the time back, or when the add is stopped from the Lock Screen.
    static func start(album: String, onExpire: @escaping @MainActor () -> Void) -> AlbumBackground? {
        if SongsTestProbe.enabled {
            // `--album-background` stands for an iPhone where iOS accepts the task, which the Simulator never does.
            guard ProcessInfo.processInfo.arguments.contains("--album-background") else { return nil }
            return AlbumBackground(title: title(album), onExpire: onExpire)
        }
        let background = AlbumBackground(title: title(album), onExpire: onExpire)
        // Each add registers its own identifier, since iOS stops an app that registers one identifier twice.
        let identifier = identifierPrefix + UUID().uuidString
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak background] task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask, let background else { return task.setTaskCompleted(success: false) }
                background.attach(task)
            }
        }
        guard registered else {
            log.error("iOS didn't take the task of an album: \(identifier, privacy: .public) isn't permitted")
            return nil
        }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title(album), subtitle: subtitle(completed: 0, total: 0))
        // Run now or not at all, since a task that waits for its turn would leave the add running while the app is open.
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            log.notice("iOS refused the task of an album: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        return background
    }

    /// `Adding Night Drive`, which iOS shows as the title of the task.
    static func title(_ album: String) -> String { "Adding \(album)" }

    /// `3 of 12 songs`, which iOS shows under the title.
    static func subtitle(completed: Int, total: Int) -> String {
        total > 0 ? "\(completed) of \(total) songs" : "Reading the album"
    }

    private func attach(_ task: BGContinuedProcessingTask) {
        guard !ended else { return task.setTaskCompleted(success: true) }
        self.task = task
        task.progress.totalUnitCount = 1000
        task.expirationHandler = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.ended else { return }
                    log.notice("iOS ended the task of an album")
                    self.onExpire()
                }
            }
        }
        show()
    }

    /// The songs that are done, and the part of the song that downloads.
    func update(_ status: AlbumStatus) {
        progress = (status.completed, status.total, status.progress ?? 0)
        if let title = status.title { self.title = Self.title(title) }
        show()
    }

    private func show() {
        guard let task else { return }
        // iOS ends a task whose progress stops moving, so the part of a song counts too, not only whole songs.
        task.progress.completedUnitCount = Int64(min(999, max(0, progress.part * 1000)))
        task.updateTitle(title, subtitle: Self.subtitle(completed: progress.completed, total: progress.total))
    }

    /// The add ended: it was added, failed, or stopped.
    func end(success: Bool) {
        guard !ended else { return }
        ended = true
        if let task {
            task.progress.completedUnitCount = success ? 1000 : task.progress.completedUnitCount
            task.setTaskCompleted(success: success)
        }
        task = nil
    }
}
