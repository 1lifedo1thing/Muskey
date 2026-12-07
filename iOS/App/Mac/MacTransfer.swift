import Foundation

/// One download or upload with its progress, on a session of its own, since URLSession's async calls don't report the
/// bytes as they arrive. A download lands in `destination` (replacing a file there) only once it is whole.
final class MacTransfer: NSObject, URLSessionDownloadDelegate, URLSessionDataDelegate, @unchecked Sendable {
    struct Result: Sendable {
        let response: HTTPURLResponse
        let bytes: Int64
        let seconds: Double
        let body: Data
    }

    enum Failure: LocalizedError {
        case status(Int, String)

        var errorDescription: String? {
            switch self {
            case let .status(code, text): text.isEmpty ? "The Mac answered \(code)" : text
            }
        }
    }

    private let destination: URL?
    private let progress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Result, Error>?
    private var started = Date()
    private var body = Data()
    private var moved: Error?
    private var expected: Int64 = 0

    private init(destination: URL?, progress: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    static func download(_ request: URLRequest, to destination: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Result {
        let transfer = MacTransfer(destination: destination, progress: progress)
        return try await transfer.run { $0.downloadTask(with: request) }
    }

    static func upload(_ request: URLRequest, from file: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Result {
        let transfer = MacTransfer(destination: nil, progress: progress)
        transfer.expected = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        return try await transfer.run { $0.uploadTask(with: request, fromFile: file) }
    }

    private func run(_ make: (URLSession) -> URLSessionTask) async throws -> Result {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 6 * 3600
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = make(session)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { self.continuation = continuation }
                started = Date()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func finish(_ result: Swift.Result<Result, Error>) {
        let continuation = lock.withLock { () -> CheckedContinuation<Result, Error>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file at `location` is removed when this returns, so it moves now; a failed answer's body is kept as text.
        guard let destination, let response = downloadTask.response as? HTTPURLResponse else { return }
        if (200 ..< 300).contains(response.statusCode) {
            do {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
            } catch {
                moved = error
            }
        } else {
            body = (try? Data(contentsOf: location)) ?? Data()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        let total = totalBytesExpectedToSend > 0 ? totalBytesExpectedToSend : expected
        guard total > 0 else { return }
        progress(Double(totalBytesSent) / Double(total))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { return finish(.failure(error)) }
        guard let response = task.response as? HTTPURLResponse else { return finish(.failure(URLError(.badServerResponse))) }
        guard (200 ..< 300).contains(response.statusCode) else {
            return finish(.failure(Failure.status(response.statusCode, String(data: body, encoding: .utf8) ?? "")))
        }
        if let moved { return finish(.failure(moved)) }
        let bytes = task is URLSessionDownloadTask ? task.countOfBytesReceived : task.countOfBytesSent
        progress(1)
        finish(.success(Result(response: response, bytes: bytes, seconds: Date().timeIntervalSince(started), body: body)))
    }
}
