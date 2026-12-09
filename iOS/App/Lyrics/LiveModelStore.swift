import CoreML
import CryptoKit
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Models")

extension ModelKind {
    /// The hosted file, the same one that the Mac downloads.
    var hosted: HostedModel {
        switch self {
        case .instruments: .stems
        case .lyricsTiming: .aligner
        case .winds: .winds
        case .notes: .dettato
        }
    }

    /// Where the installed model lives in the models folder: a compiled model for the stems and winds, a folder for
    /// the lyrics timing model and Dettato, the same names as on the Mac.
    var installedName: String {
        switch self {
        case .instruments: "BSRoformerSW-388.mlmodelc"
        case .winds: "BSRoformerWinds-388.mlmodelc"
        case .lyricsTiming: "Aligner"
        case .notes: "Dettato"
        }
    }

    /// Files that a complete install has, relative to `installedName`.
    var requiredFiles: [String] {
        switch self {
        case .instruments, .winds: ["coremldata.bin"]
        case .lyricsTiming: ["Aligner.mlmodelc/coremldata.bin", "labels.json"]
        case .notes: (1 ... 4).map { "Part\($0).mlmodelc/coremldata.bin" } + ["gru.bin"]
        }
    }
}

/// Downloads the models into Application Support/Models, checks each against its SHA-256, unpacks it and compiles it
/// for this iPhone, like the Mac's ModelDownload. Downloads run in a background URLSession, so they go on while the
/// app is in the background, and a download that finished while the app wasn't running is installed at the next
/// launch.
@MainActor
final class LiveModelStore: NSObject, ModelStore {
    static let shared = LiveModelStore()

    /// Application Support/Models. Tests point it at a folder of their own.
    nonisolated(unsafe) static var folder: URL = URL.applicationSupportDirectory.appending(path: "Models")

    nonisolated static func location(of model: ModelKind) -> URL { folder.appending(path: model.installedName) }

    nonisolated static func isInstalled(_ model: ModelKind) -> Bool {
        model.requiredFiles.allSatisfy { FileManager.default.fileExists(atPath: location(of: model).appending(path: $0).path) }
    }

    /// A model installed from an earlier hosted file than the one this version downloads. Only the lyrics timing
    /// model has had a second file so far, so only its installs record which file they came from.
    nonisolated static func isOutdated(_ model: ModelKind) -> Bool {
        model == .lyricsTiming && isInstalled(model) && !model.hosted.isSource(of: location(of: model))
    }

    /// Called by the app delegate when iOS wakes the app for the events of the background session.
    static var backgroundEventsDone: (() -> Void)?
    static let sessionIdentifier = "com.lowtechguys.Muskey.models"

    private(set) var downloading: [ModelKind: Double] = [:]
    var onChange: (() -> Void)?

    private let identifier: String?
    private lazy var relay = DownloadRelay(store: self)
    private lazy var session: URLSession = {
        let configuration = identifier.map { URLSessionConfiguration.background(withIdentifier: $0) } ?? .default
        // A download that someone started runs now, not when iOS finds it convenient.
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.timeoutIntervalForResource = 6 * 3600
        return URLSession(configuration: configuration, delegate: relay, delegateQueue: nil)
    }()

    private var tasks: [ModelKind: URLSessionDownloadTask] = [:]
    private var waiting: [ModelKind: [CheckedContinuation<Void, Error>]] = [:]

    /// `identifier` names the background session; nil runs the downloads in the foreground. Only one store may use an
    /// identifier, since iOS sends the events of a background session to the first session made with it.
    init(identifier: String? = LiveModelStore.sessionIdentifier) {
        self.identifier = identifier
        super.init()
        if identifier == Self.sessionIdentifier { Self.removeLeftovers() }
        // Picks up downloads that went on while the app wasn't running.
        session.getAllTasks { tasks in
            let running = tasks.compactMap { task -> (ModelKind, URLSessionDownloadTask)? in
                guard let download = task as? URLSessionDownloadTask, let kind = task.taskDescription.flatMap(ModelKind.init(rawValue:)),
                      task.state == .running || task.state == .suspended else { return nil }
                return (kind, download)
            }
            Task { @MainActor in
                for (kind, task) in running where self.tasks[kind] == nil {
                    self.tasks[kind] = task
                    self.downloading[kind] = task.progress.fractionCompleted
                }
                if !running.isEmpty { self.onChange?() }
            }
        }
    }

    func url(of model: ModelKind) -> URL? { Self.isInstalled(model) ? Self.location(of: model) : nil }

    func outdated(_ model: ModelKind) -> Bool { Self.isOutdated(model) }

    /// Downloads and installs the model, or the current one in place of an outdated install, which keeps working until
    /// the new one replaces it.
    func download(_ model: ModelKind) async throws {
        if Self.isInstalled(model), !Self.isOutdated(model) { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            waiting[model, default: []].append(continuation)
            guard tasks[model] == nil else { return }
            let task = session.downloadTask(with: model.hosted.url)
            task.taskDescription = model.rawValue
            task.countOfBytesClientExpectsToReceive = Int64(model.hosted.size)
            tasks[model] = task
            downloading[model] = 0
            log.notice("downloading \(model.name, privacy: .public)")
            task.resume()
            onChange?()
        }
    }

    func remove(_ model: ModelKind) {
        if let task = tasks.removeValue(forKey: model) {
            task.cancel()
            downloading[model] = nil
            finish(model, with: CancellationError())
        }
        switch model {
        case .lyricsTiming: AlignerModel.unload()
        case .notes: Dettato.unload()
        case .instruments, .winds: break
        }
        try? FileManager.default.removeItem(at: Self.location(of: model))
        log.notice("removed \(model.name, privacy: .public)")
        onChange?()
    }

    // MARK: Session events

    fileprivate func progressed(_ model: ModelKind, _ fraction: Double) {
        guard tasks[model] != nil else { return }
        // The bar stops short of full while the model is checked and compiled.
        downloading[model] = min(0.99, fraction)
        onChange?()
    }

    /// The downloaded file, already moved out of the session's temporary folder.
    fileprivate func downloaded(_ model: ModelKind, file: URL?, status: Int, error: Error?) {
        guard tasks[model] != nil || !(waiting[model] ?? []).isEmpty || file != nil else { return }
        guard let file, error == nil, status == 200 else {
            if let file { try? FileManager.default.removeItem(at: file) }
            tasks[model] = nil
            downloading[model] = nil
            log.error("\(model.name, privacy: .public) download failed: \(error.map { "\($0)" } ?? "HTTP \(status)", privacy: .public)")
            finish(model, with: error ?? URLError(.badServerResponse))
            onChange?()
            return
        }
        downloading[model] = 0.99
        onChange?()
        Task.detached(priority: .utility) {
            let result = await Result(catching: { try await Self.install(model, from: file) })
            await MainActor.run {
                self.tasks[model] = nil
                self.downloading[model] = nil
                switch result {
                case .success: log.notice("\(model.name, privacy: .public) installed")
                case let .failure(error): log.error("\(model.name, privacy: .public) install failed: \(error, privacy: .public)")
                }
                self.finish(model, with: result.error)
                self.onChange?()
            }
        }
    }

    private func finish(_ model: ModelKind, with error: Error?) {
        for continuation in waiting.removeValue(forKey: model) ?? [] {
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        }
    }

    // MARK: Installing

    /// Checks the file, unpacks it, compiles its packages and puts the model in its place. Runs off the main thread.
    nonisolated static func install(_ model: ModelKind, from file: URL) async throws {
        defer { try? FileManager.default.removeItem(at: file) }
        guard try digest(of: file) == model.hosted.sha256 else { throw ZipArchive.Failure(message: "The \(model.name) model didn't download whole") }
        let work = FileManager.default.temporaryDirectory.appending(path: "muskey-model-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let unpacked = work.appending(path: "Unpacked"), ready = work.appending(path: "Ready")
        try ZipArchive.extract(file, to: unpacked)
        try FileManager.default.createDirectory(at: ready, withIntermediateDirectories: true)
        let result: URL
        switch model {
        case .instruments, .winds:
            let name = model.installedName.replacingOccurrences(of: ".mlmodelc", with: ".mlpackage")
            result = try await compile(unpacked.appending(path: name), into: ready.appending(path: model.installedName))
        case .lyricsTiming:
            _ = try await compile(unpacked.appending(path: "Aligner/Aligner.mlpackage"), into: ready.appending(path: "Aligner.mlmodelc"))
            // The notice of the model's licence stays next to its weights.
            for name in ["labels.json", "NOTICE.txt"] where FileManager.default.fileExists(atPath: unpacked.appending(path: "Aligner/\(name)").path) {
                try FileManager.default.moveItem(at: unpacked.appending(path: "Aligner/\(name)"), to: ready.appending(path: name))
            }
            try model.hosted.mark(ready)
            result = ready
        case .notes:
            for part in 1 ... 4 {
                _ = try await compile(unpacked.appending(path: "Dettato/Part\(part).mlpackage"), into: ready.appending(path: "Part\(part).mlmodelc"))
            }
            for name in ["gru.bin", "config.json"] {
                try FileManager.default.moveItem(at: unpacked.appending(path: "Dettato/\(name)"), to: ready.appending(path: name))
            }
            result = ready
        }
        try place(result, at: location(of: model))
        guard isInstalled(model) else { throw ZipArchive.Failure(message: "The \(model.name) model is missing files after installing") }
    }

    nonisolated private static func compile(_ package: URL, into destination: URL) async throws -> URL {
        let compiled = try await MLModel.compileModel(at: package)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: compiled, to: destination)
        return destination
    }

    nonisolated static func place(_ item: URL, at destination: URL) throws {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: item)
        } else {
            try FileManager.default.moveItem(at: item, to: destination)
        }
        // The models download again in a minute, so they stay out of the iPhone's backups.
        var url = destination
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Downloads and unpacked models that an install left in the temporary folder when the app was quit during it. A
    /// model is hundreds of MB, and iOS empties that folder only when it needs the space. An install takes minutes at
    /// most, so anything older than an hour belongs to none.
    nonisolated static func removeLeftovers() {
        let temporary = FileManager.default.temporaryDirectory
        let items = (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for item in items where item.lastPathComponent.hasPrefix("muskey-model-") {
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < Date().addingTimeInterval(-3600) { try? FileManager.default.removeItem(at: item) }
        }
    }

    /// The SHA-256 of a file, read 8 MB at a time so a large model isn't read into memory whole.
    nonisolated static func digest(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    fileprivate func eventsFinished() {
        Self.backgroundEventsDone?()
        Self.backgroundEventsDone = nil
    }
}

/// The background session's delegate. Its calls come on the session's queue, and the file of a finished download is
/// gone once `didFinishDownloadingTo` returns, so it is moved before the store hears about it on the main thread.
private final class DownloadRelay: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    weak var store: LiveModelStore?
    /// Downloads that ended with a file, whose completion is reported once the task ends.
    private let finished = OSAllocatedUnfairLock(initialState: [Int: URL]())

    init(store: LiveModelStore) { self.store = store }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten written: Int64,
                    totalBytesExpectedToWrite expected: Int64)
    {
        guard let kind = downloadTask.taskDescription.flatMap(ModelKind.init(rawValue:)) else { return }
        let total = expected > 0 ? expected : Int64(kind.hosted.size)
        let fraction = Double(written) / Double(max(1, total))
        Task { @MainActor [weak store] in store?.progressed(kind, fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let kept = FileManager.default.temporaryDirectory.appending(path: "muskey-model-\(UUID().uuidString).zip")
        if (try? FileManager.default.moveItem(at: location, to: kept)) != nil {
            finished.withLock { $0[downloadTask.taskIdentifier] = kept }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let kind = task.taskDescription.flatMap(ModelKind.init(rawValue:)) else { return }
        let file = finished.withLock { $0.removeValue(forKey: task.taskIdentifier) }
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        // A download cancelled by Remove reports nothing more.
        if (error as? URLError)?.code == .cancelled { if let file { try? FileManager.default.removeItem(at: file) }; return }
        Task { @MainActor [weak store] in store?.downloaded(kind, file: file, status: status, error: error) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor [weak store] in store?.eventsFinished() }
    }
}

private extension Result where Failure == Error {
    init(catching body: () async throws -> Success) async {
        do { self = try .success(await body()) } catch { self = .failure(error) }
    }

    var error: Error? {
        if case let .failure(error) = self { return error }
        return nil
    }
}
