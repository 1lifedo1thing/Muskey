import Foundation
import JavaScriptCore
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Python")

/// CPython inside the app, which runs yt-dlp when no Mac answers. It starts once, off the main thread, the first time a
/// link is read on the iPhone, and stays up while the app runs. Its standard library, yt-dlp and `muskey_ytdlp.py` are
/// in the app's `python` folder, put there by the Python build phase.
enum PythonRuntime {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { "Python didn't start: \(message)" }
    }

    /// The app's `python` folder.
    static var home: URL { Bundle.main.bundleURL.appending(path: "python") }

    /// Everything Python imports from, in order: Muskey's module and certifi, yt-dlp, the standard library, the build's
    /// settings and the binary modules. A downloaded yt-dlp goes in front of these, from Python.
    static var paths: [URL] {
        let lib = home.appending(path: "lib")
        return [home.appending(path: "app"), home.appending(path: "app/app_packages.zip"), lib.appending(path: "python315.zip"),
                lib.appending(path: "python3.15"), lib.appending(path: "python3.15/lib-dynload")]
    }

    private static let queue = DispatchQueue(label: "com.lowtechguys.Muskey.python")
    nonisolated(unsafe) private static var outcome: Result<Double, Failure>?

    /// Starts the interpreter, or returns how the first start went. The seconds are how long that start took.
    @discardableResult
    static func start() async throws -> Double {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if outcome == nil { outcome = startNow() }
                continuation.resume(with: outcome!)
            }
        }
    }

    private static func startNow() -> Result<Double, Failure> {
        let started = Date()
        guard FileManager.default.fileExists(atPath: home.appending(path: "lib/python315.zip").path) else {
            return .failure(Failure(message: "the app has no Python library"))
        }
        let callbacks = MuskeyPythonCallbacks(runJS: { script in strdup(JavaScript.run(String(cString: script))) },
                                              log: { text in log.notice("\(String(cString: text), privacy: .public)") },
                                              progress: { job, done, total in PythonJobs.report(String(cString: job), done, total) },
                                              cancelled: { job in PythonJobs.isCancelled(String(cString: job)) ? 1 : 0 })
        let copies = paths.map { strdup($0.path)! }
        defer { copies.forEach { free($0) } }
        let error = copies.map { UnsafePointer($0) }.withUnsafeBufferPointer { buffer in
            muskey_python_start(home.path, buffer.baseAddress!, Int32(buffer.count), callbacks)
        }
        if let error {
            let message = String(cString: error)
            free(error)
            log.error("Python didn't start: \(message, privacy: .public)")
            return .failure(Failure(message: message))
        }
        let seconds = Date().timeIntervalSince(started)
        log.notice("Python started in \(String(format: "%.2f", seconds), privacy: .public) s")
        return .success(seconds)
    }

    /// Calls a function of `muskey_ytdlp` with a JSON string, on a thread of its own, and returns its JSON answer.
    static func call(_ function: String, _ argument: String) async throws -> Data {
        try await start()
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let answer = muskey_python_call("muskey_ytdlp", function, argument)
                let data = Data(bytes: answer, count: strlen(answer))
                free(answer)
                continuation.resume(returning: data)
            }
        }
    }
}

/// The downloads that yt-dlp makes itself, by the job's name: where their progress goes, and which ones were ended.
enum PythonJobs {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: @Sendable (Double) -> Void] = [:]
    nonisolated(unsafe) private static var cancelled: Set<String> = []

    static func begin(_ job: String, progress: @escaping @Sendable (Double) -> Void) {
        lock.withLock { handlers[job] = progress }
    }

    static func end(_ job: String) {
        lock.withLock {
            handlers[job] = nil
            cancelled.remove(job)
        }
    }

    static func cancel(_ job: String) {
        lock.withLock { _ = cancelled.insert(job) }
    }

    fileprivate static func report(_ job: String, _ done: Double, _ total: Double) {
        guard total > 0, let handler = lock.withLock({ handlers[job] }) else { return }
        handler(min(1, done / total))
    }

    fileprivate static func isCancelled(_ job: String) -> Bool {
        lock.withLock { cancelled.contains(job) }
    }
}

/// Runs YouTube's challenge scripts for yt-dlp. JavaScriptCore runs without its JIT inside an iPhone app, so a script
/// that parses YouTube's whole player takes a few seconds; yt-dlp keeps the parsed player for the solves after it.
enum JavaScript {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var machine: JSVirtualMachine?

    private final class Output {
        var lines: [String] = []
        var error: String?
    }

    /// The script's `console.log` lines, or the exception that stopped it, as `{"output": …, "error": …}`.
    static func run(_ script: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        let started = Date()
        if machine == nil { machine = JSVirtualMachine() }
        guard let machine, let context = JSContext(virtualMachine: machine) else {
            return #"{"output": "", "error": "JavaScriptCore didn't start"}"#
        }
        let output = Output()
        let write: @convention(block) () -> Void = {
            let values = (JSContext.currentArguments() as? [JSValue]) ?? []
            output.lines.append(values.map { $0.toString() ?? "" }.joined(separator: " "))
        }
        let ignore: @convention(block) () -> Void = {}
        let console = JSValue(newObjectIn: context)
        console?.setObject(write, forKeyedSubscript: "log" as NSString)
        console?.setObject(ignore, forKeyedSubscript: "warn" as NSString)
        console?.setObject(ignore, forKeyedSubscript: "error" as NSString)
        context.setObject(console, forKeyedSubscript: "console" as NSString)
        context.exceptionHandler = { _, exception in output.error = exception?.toString() ?? "an exception" }
        context.evaluateScript(script)
        log.notice("JavaScriptCore ran \(script.utf8.count / 1024, privacy: .public) KB in \(String(format: "%.2f", Date().timeIntervalSince(started)), privacy: .public) s")
        let answer: [String: Any] = ["output": output.lines.joined(separator: "\n"), "error": output.error ?? NSNull()]
        guard let data = try? JSONSerialization.data(withJSONObject: answer) else { return #"{"output": "", "error": "unreadable output"}"# }
        return String(decoding: data, as: UTF8.self)
    }
}
