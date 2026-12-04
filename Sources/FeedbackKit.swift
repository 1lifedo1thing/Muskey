//
//  FeedbackKit.swift
//
//  A "Send feedback" window that sends a zip of debug info along with every report, so a report
//  arrives with the logs, settings and crash reports that explain it, and nobody has to ask for
//  them afterwards. The user can also record 30 seconds of the app's live log, debug lines
//  included, while making the problem happen.
//
//  This file uses only the system frameworks and knows nothing about the app it is in, so it
//  moves between apps unchanged. To bring it to another app:
//
//  1. Copy this file, and a template image of the Discord logo into the asset catalog.
//  2. Describe the app in one `FeedbackApp`: its name, endpoint and key, its Discord invite, the
//     log subsystem to collect, the settings keys to blank, and any files of its own that a
//     report needs (Lunar adds its display state, see LunarFeedback.swift).
//  3. Show the window with `FeedbackWindow(app:).show()`, or host `FeedbackView` in a window of
//     the app's own, and add `FeedbackMenu.contactItem(app, sendDebugData:)` to its menus. Open
//     it from the app's URL handler too, for `FeedbackKit.isFeedbackURL(url)`, so a support reply
//     can link `https://<app's redirect host>/feedback` instead of a walk through the menus.
//  4. Give the app a key on the support server and a POST route on the app's own host that
//     reaches the feedback endpoint. Reports then land in the dashboard and in triage with the
//     app's name on them.
//
//  Everything goes to one private endpoint whichever channel the user picks. For Email the server
//  files a contact message that lands in triage like any other, with the reply going to the
//  address typed in the window. For Discord the server only keeps the zip, and the user pastes a
//  short message carrying its reference, so serials and settings never reach a public channel.
//

import Cocoa
import OSLog
import SwiftUI

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "FeedbackKit", category: "Feedback")

// MARK: - FeedbackApp

/// Everything the feedback window needs to know about the app it is in.
struct FeedbackApp {
    /// Shown in the window, the summary and the Discord message, and sent as the report's `app`.
    var name: String
    var endpoint: URL
    var key: String
    /// Log lines whose subsystem starts with this go into the debug info.
    var logSubsystem: String
    /// The exact subsystems whose debug lines "Keep debug logs" has macOS keep. Empty means
    /// `logSubsystem` alone.
    var keptSubsystems: [String] = []
    /// The app's CLI in `Contents/Helpers`, by file name. "Keep debug logs" runs a root-owned copy
    /// of it as the daemon's program, and the CLI hands its arguments to `/bin/sh`. System Settings
    /// lists a daemon by the signature of its program, so a program signed with the app's team is
    /// listed under the app, where `/bin/sh` is listed as "sh" from an unknown developer.
    var keptLogsProgram: String?
    /// Joined with OR to what the 30-second recording takes, as a `log` predicate: system processes
    /// whose lines explain the app's problems (Lunar: corebrightnessd).
    var recordingExtraPredicate: String?
    /// The web contact form, for the "Contact form" menu item.
    var contactForm: @MainActor () -> URL
    var discordInvite: URL
    var discordServer: String
    var discordChannel: String
    /// A template image, tinted by the window.
    var discordIcon: SwiftUI.Image
    var accent: Color
    var messagePlaceholder: LocalizedStringResource
    /// Under "Attach debug info", before the size of the zip.
    var debugInfoContents: LocalizedStringResource
    /// Settings keys whose values are blanked in `settings.plist`, as a case-insensitive regular
    /// expression: licences, keys, tokens, addresses.
    var redactedSettings: String
    /// Lines added at the end of `summary.txt`, read on the main thread.
    var summaryLines: @MainActor () -> [String] = { [] }
    /// Files of the app's own, by name, read on the main thread.
    var mainThreadParts: @MainActor () -> [String: String] = { [:] }
    /// Files of the app's own, by name, read off the main thread (slow commands, big files).
    var backgroundParts: () -> [String: String] = { [:] }
    /// Sent with the report, like a user id or a licence code.
    var uploadFields: @MainActor () -> [String: String] = { [:] }
    /// The reply address offered before one was typed, like the licence email.
    var defaultEmail: @MainActor () -> String? = { nil }
    /// Kinds of things the user can add to a report from lists (Lunar: displays and features).
    /// "Files…" is always there after them.
    var pickers: [FeedbackPicker] = []
    /// Replaces the window's header, for an app with a header style of its own.
    var header: (@MainActor (FeedbackHeader) -> AnyView)?
    /// The rows of the Permissions window, in the order the window shows them. An app with none
    /// gets no "Permissions…" item.
    var permissions: [PermissionRow] = []

    /// The invite in the Discord app when it is installed, in the browser otherwise. The invite
    /// link alone opened the browser, where people are often signed in with another account or
    /// not at all (LF-NJXDS7). The app takes `discord://` links only, and shows the path of one
    /// (`/invite/<code>`) in its window.
    @MainActor func openDiscord() {
        let code = discordInvite.lastPathComponent
        if !code.isEmpty, let appLink = URL(string: "discord://-/invite/\(code)"),
           NSWorkspace.shared.urlForApplication(toOpen: appLink) != nil
        {
            NSWorkspace.shared.open(appLink)
            return
        }
        NSWorkspace.shared.open(discordInvite)
    }
}

// MARK: - FeedbackItem

/// Something the user adds to a report: a file, or a thing in the app (a display, a window, a
/// search) that the report names in `picked.txt`, with any files and text that come with it.
struct FeedbackItem: Identifiable, Hashable {
    init(id: String, title: String, subtitle: String? = nil, symbol: String = "doc", icon: NSImage? = nil, files: [URL] = [], details: String? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.icon = icon
        self.files = files
        self.details = details
    }

    let id: String
    let title: String
    let subtitle: String?
    /// Shown when there is no `icon`.
    let symbol: String
    let icon: NSImage?
    /// Copied into the report's `attachments` folder.
    let files: [URL]
    /// Written under the item in `picked.txt`.
    let details: String?
    /// The list it came from, which titles its part of `picked.txt`.
    var kind = ""

    var filesSize: Int {
        files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// The path with every link followed. `resolvingSymlinksInPath` turns `/private/tmp` back
    /// into the `/tmp` link, so it can't tell a link to a folder from a file.
    static func realURL(_ url: URL) -> URL {
        guard let resolved = realpath(url.path, nil) else { return url }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }

    /// A link stands for the file it points to: the report gets that file, at its real size.
    static func file(_ url: URL) -> FeedbackItem {
        let url = realURL(url)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return FeedbackItem(
            id: "file:\(url.path)",
            title: url.lastPathComponent,
            subtitle: FeedbackKit.sizeText(size),
            icon: NSWorkspace.shared.icon(forFile: url.path),
            files: [url]
        )
    }

    static func == (lhs: FeedbackItem, rhs: FeedbackItem) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// MARK: - FeedbackPicker

/// One kind of thing to pick from, as a button in the window that opens a searchable list.
struct FeedbackPicker: Identifiable {
    let id: String
    let title: LocalizedStringResource
    let symbol: String
    /// Read each time the list opens.
    let items: @MainActor () -> [FeedbackItem]
}

// MARK: - FeedbackKit

enum FeedbackKit {
    struct RunResult {
        let success: Bool
        let output: String
        let error: String
    }

    /// True for a build like 7.0.0b7, which only the beta channel offers.
    static let isBetaBuild: Bool = version.contains(#/\d+b\d+$/#)

    /// When this process started, from the kernel's process table.
    static let launchDate: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else {
            return Date()
        }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }()

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }
    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    }

    /// Something like "27.2", or "27.2.1" for a patch release.
    static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.patchVersion > 0 ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" : "\(v.majorVersion).\(v.minorVersion)"
    }

    /// Something like "macOS 27.2 (26B123)".
    static var osDescription: String {
        guard let build = sysctlString("kern.osversion") else {
            return "macOS \(osVersion)"
        }
        return "macOS \(osVersion) (\(build))"
    }

    /// Something like "Mac17,2".
    static var modelIdentifier: String {
        sysctlString("hw.model") ?? "Mac"
    }

    static var chip: String? {
        sysctlString("machdep.cpu.brand_string")
    }

    /// True for `<scheme>://feedback`, which opens the feedback window. Support replies link the
    /// public redirect instead (`https://app.lunar.fyi/feedback`, `https://rcmd.lowtechguys.com/feedback`),
    /// because mail clients drop links with a custom scheme, and the redirect sends the browser on
    /// to the scheme. `rcmd:/feedback`, with one slash, counts too.
    static func isFeedbackURL(_ url: URL) -> Bool {
        let parts = ([url.host ?? ""] + url.pathComponents).filter { !$0.isEmpty && $0 != "/" }
        return parts.first?.lowercased() == "feedback"
    }

    /// The channel a feedback URL picks with `?channel=email` or `?channel=discord`.
    static func channel(in url: URL) -> FeedbackChannel? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "channel" }?.value
            .flatMap { FeedbackChannel(rawValue: $0.lowercased()) }
    }

    #if DEBUG
        /// `<scheme>://feedback?test=send`, Debug builds only: collect the debug info, pick the first
        /// item of each list, and send it as a Discord report marked as a test, without the window,
        /// so the whole path from the app to the dashboard and triage can be checked without
        /// clicking. The reference goes to the log (category `Feedback`, "Test feedback report sent").
        /// Each `file=<absolute path>` adds that file under Files, the way a drop does, so the
        /// `attachments` folder can be checked too.
        static func handleTestSend(_ url: URL, app: FeedbackApp) -> Bool {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard isFeedbackURL(url), items.contains(where: { $0.name == "test" && $0.value == "send" }) else {
                return false
            }
            let files = items.filter { $0.name == "file" }.compactMap(\.value).map { URL(fileURLWithPath: $0) }
            Task { @MainActor in
                do {
                    var dump = try await FeedbackDump.collect(app)
                    // The first item of each list, so triage sees a real picked.txt, with its files
                    // left out: a test only sends the files its URL names.
                    var picks = app.pickers.compactMap { picker in
                        picker.items().first.map { item in
                            var pick = FeedbackItem(
                                id: item.id, title: item.title, subtitle: item.subtitle,
                                symbol: item.symbol, icon: item.icon, details: item.details
                            )
                            pick.kind = String(localized: picker.title)
                            return pick
                        }
                    }
                    for file in files.map(FeedbackItem.realURL) {
                        var item = FeedbackItem.file(file)
                        item.kind = String(localized: "Files")
                        picks.append(item)
                    }
                    if !picks.isEmpty {
                        dump = try await FeedbackDump.addAttachments(app, picks)
                    }
                    let id = try await FeedbackUpload.send(
                        app,
                        channel: .discord,
                        message: "[test] End-to-end check of the feedback path from \(app.name) \(version), sent by a Debug build. Not a user report.",
                        email: "",
                        dump: dump.url
                    )
                    log.notice("Test feedback report sent: \(id, privacy: .public) (\(dump.size) bytes)")
                } catch {
                    log.error("Test feedback report failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            return true
        }
    #endif

    /// "22.8 KB" under 0.1 MB, "3.2 MB" above, with a decimal point whatever the region says.
    static func sizeText(_ bytes: Int) -> String {
        bytes < 100_000
            ? String(format: "%.1f KB", Double(bytes) / 1000)
            : String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }

    /// "2048", "12 345": a narrow no-break space between thousands from five digits up, whatever
    /// the region says.
    static func spaced(_ n: Int) -> String {
        let digits = String(n)
        guard digits.count >= 5 else { return digits }
        var out = ""
        for (i, c) in digits.reversed().enumerated() {
            if i > 0, i % 3 == 0 {
                out.append("\u{202F}")
            }
            out.append(c)
        }
        return String(out.reversed())
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    static func json(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            return try String(decoding: encoder.encode(value), as: UTF8.self)
        } catch {
            return "Could not encode: \(error)"
        }
    }

    /// Runs a command and kills it after `timeout`. The output goes through files rather than
    /// pipes, so a command that prints megabytes can't block on a full pipe.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval) -> RunResult {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("feedback-run-\(UUID().uuidString)", isDirectory: true)
        let outURL = dir.appendingPathComponent("out")
        let errURL = dir.appendingPathComponent("err")
        defer { try? fm.removeItem(at: dir) }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            fm.createFile(atPath: outURL.path, contents: nil)
            fm.createFile(atPath: errURL.path, contents: nil)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = args
            process.standardOutput = try FileHandle(forWritingTo: outURL)
            process.standardError = try FileHandle(forWritingTo: errURL)
            try process.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning {
                    process.terminate()
                }
            }
            process.waitUntilExit()
            let output = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
            let error = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
            return RunResult(success: process.terminationReason == .exit && process.terminationStatus == 0, output: output, error: error)
        } catch {
            return RunResult(success: false, output: "", error: "\(error)")
        }
    }
}

// MARK: - FeedbackDump

/// One zip with what a report needs and nothing the user did not see go out: a summary of the app
/// and the Mac, the settings with licence and account values blanked, the app's log from this run
/// and the runs before it, recent crash reports, and the app's own files.
enum FeedbackDump {
    struct Collected: Equatable {
        let url: URL
        let size: Int

        var sizeText: String {
            FeedbackKit.sizeText(size)
        }
    }

    enum CollectError: LocalizedError {
        case zip(String)
        case tooLarge(Int)

        var errorDescription: String? {
            switch self {
            case let .zip(output): "ditto failed: \(output)"
            case let .tooLarge(size): String(localized: "The report is \(FeedbackKit.sizeText(size)), over the 25 MB limit. Remove a file and send again.")
            }
        }
    }

    // MARK: Recording

    enum RecordError: LocalizedError {
        case refused(String)

        var errorDescription: String? {
            switch self {
            case let .refused(output): output
            }
        }
    }

    /// One pass over the log store of the process, keeping the newest `maxLogBytes`.
    struct LogRead {
        typealias Line = (date: Date, text: String)

        var lines: [Line] = []
        /// Lines before `head` were dropped for the size cap: oldest first, the oldest kept line
        /// goes when a newer one arrives.
        var head = 0
        var bytes = 0
        var oldestFirst = true
        var dropped = false
        var stopped = false

        var kept: ArraySlice<Line> {
            lines[head...]
        }

        /// Reads the lines since `since`, and returns an error line when the store refused.
        mutating func read(_ store: OSLogStore, subsystem: String, since: Date, timeLimit: TimeInterval, formatter: DateFormatter) -> String? {
            let predicate = NSPredicate(
                format: "(subsystem BEGINSWITH %@ OR messageType == error OR messageType == fault) AND date >= %@",
                subsystem, since as NSDate
            )
            let entries: AnySequence<OSLogEntry>
            do {
                entries = try store.getEntries(matching: predicate)
            } catch {
                return "Could not read the log: \(error)\n"
            }

            let deadline = Date().addingTimeInterval(timeLimit)
            for case let entry as OSLogEntryLog in entries {
                guard entry.date >= since else { continue }
                if lines.count == head + 1 {
                    oldestFirst = entry.date >= lines[head].date
                }
                let text = "\(formatter.string(from: entry.date)) \(FeedbackDump.levelMark(entry.level)) [\(entry.category)] \(entry.composedMessage)"
                lines.append((entry.date, text))
                bytes += text.utf8.count + 1
                if bytes > FeedbackDump.maxLogBytes {
                    dropped = true
                    guard oldestFirst else {
                        // Newest first: every line after this one is older.
                        bytes -= text.utf8.count + 1
                        lines.removeLast()
                        break
                    }
                    trim(toFit: FeedbackDump.maxLogBytes)
                }
                if lines.count % 2000 == 0, Date() > deadline {
                    stopped = true
                    break
                }
            }
            return nil
        }

        /// Drops the oldest kept lines until the rest fit in `limit` bytes. Only for a read that
        /// came oldest first, where the oldest line is at `head`.
        mutating func trim(toFit limit: Int) {
            while bytes > limit, head < lines.count {
                bytes -= lines[head].text.utf8.count + 1
                head += 1
                dropped = true
            }
            if head > 50000, head > lines.count / 2 {
                lines.removeFirst(head)
                head = 0
            }
        }

        mutating func keep(where included: (Line) -> Bool) {
            lines = lines[head...].filter(included)
            head = 0
            bytes = lines.reduce(0) { $0 + $1.text.utf8.count + 1 }
        }
    }

    static let logWindow: TimeInterval = 6 * 60 * 60
    static let maxLogBytes = 20_000_000
    /// OSLogStore walks every entry since `logWindow`; a chatty session can take a while, and the
    /// window shows "Collecting…" until it ends.
    static let logTimeLimit: TimeInterval = 20
    /// How far back the second read goes after the first one stopped at `logTimeLimit`.
    static let recentLogWindow: TimeInterval = 15 * 60
    static let crashReportAge: TimeInterval = 14 * 24 * 60 * 60
    static let maxCrashReports = 5

    /// The live log of the app made while the user reproduces the problem.
    static let recordingName = "reproduction.log"
    static let recordingSeconds = 30

    static func workDir(_ app: FeedbackApp) -> URL {
        // A test run gets a folder of its own: two test runs at once on one Mac (from two
        // worktrees) removed each other's files and failed the feedback tests at random.
        let suffix = isTestRun ? "-test-\(ProcessInfo.processInfo.processIdentifier)" : ""
        return FileManager.default.temporaryDirectory.appendingPathComponent("\(app.name.lowercased())-feedback\(suffix)", isDirectory: true)
    }

    static func folder(_ app: FeedbackApp) -> URL {
        workDir(app).appendingPathComponent("\(app.name) debug info", isDirectory: true)
    }
    static func zipURL(_ app: FeedbackApp) -> URL {
        workDir(app).appendingPathComponent("\(app.name) debug info.zip")
    }

    /// A collection made again for another span keeps the reproduction that the same window
    /// recorded (`keepRecording`). Any other recording on disk is from an earlier window or a test
    /// run, and goes.
    @MainActor
    static func collect(_ app: FeedbackApp, span: TimeInterval = logWindow, keepRecording: Bool = false) async throws -> Collected {
        let fm = FileManager.default
        let folder = folder(app)
        let reproduction = keepRecording ? try? Data(contentsOf: folder.appendingPathComponent(recordingName)) : nil
        try? fm.removeItem(at: workDir(app))
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if let reproduction {
            try? reproduction.write(to: folder.appendingPathComponent(recordingName))
        }

        save(summary(app, span: span), as: "summary.txt", in: folder)
        if let settings = settingsPlist(app) {
            save(settings, as: "settings.plist", in: folder)
        }
        for (name, text) in app.mainThreadParts() {
            save(text, as: name, in: folder)
        }

        let since = Date().addingTimeInterval(-span)
        let zip = zipURL(app)
        let backgroundParts = app.backgroundParts
        let subsystem = app.logSubsystem
        return try await Task.detached(priority: .userInitiated) {
            save(processLogs(subsystem: subsystem, since: since), as: "this-run.log", in: folder)
            if let earlier = earlierRunsLog(subsystem: subsystem, span: span) {
                save(earlier, as: "earlier-runs.log", in: folder)
            }
            copyCrashReports(into: folder.appendingPathComponent("crash reports", isDirectory: true))
            for (name, text) in backgroundParts() {
                save(text, as: name, in: folder)
            }
            return try compress(folder, to: zip)
        }.value
    }

    /// Adds what the user picked: their files under `attachments`, and `picked.txt` naming each
    /// pick, so triage knows which display, window or file the report is about.
    @MainActor
    static func addAttachments(_ app: FeedbackApp, _ items: [FeedbackItem]) async throws -> Collected {
        let folder = folder(app)
        let zip = zipURL(app)
        var used: Set<String> = []
        var copies: [(URL, String)] = []
        var text = "Picked in the feedback window as part of the problem.\n"
        var kinds: [String] = []
        for item in items where !kinds.contains(item.kind) {
            kinds.append(item.kind)
        }
        for kind in kinds {
            text += "\n\(kind)\n"
            for item in items where item.kind == kind {
                text += "- \(item.title)\(item.subtitle.map { ": \($0)" } ?? "")\n"
                for file in item.files {
                    var name = file.lastPathComponent
                    var n = 2
                    while used.contains(name) {
                        name = "\(n) \(file.lastPathComponent)"
                        n += 1
                    }
                    used.insert(name)
                    copies.append((file, name))
                    text += "  file: attachments/\(name)\n"
                }
                if let details = item.details {
                    text += details.split(separator: "\n", omittingEmptySubsequences: false).map { "  \($0)" }.joined(separator: "\n") + "\n"
                }
            }
        }

        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let dir = folder.appendingPathComponent("attachments", isDirectory: true)
            try? fm.removeItem(at: dir)
            if !copies.isEmpty {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            for (source, name) in copies {
                try fm.copyItem(at: source, to: dir.appendingPathComponent(name))
            }
            save(text, as: "picked.txt", in: folder)
            let collected = try compress(folder, to: zip)
            guard collected.size <= FeedbackUpload.maxBytes else {
                throw CollectError.tooLarge(collected.size)
            }
            return collected
        }.value
    }

    static func compress(_ folder: URL, to zip: URL) throws -> Collected {
        try? FileManager.default.removeItem(at: zip)
        let result = FeedbackKit.run("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--noextattr", "--noacl", "--keepParent", folder.path, zip.path], timeout: 60)
        guard result.success else {
            throw CollectError.zip(result.error.isEmpty ? "exit status unknown" : result.error)
        }
        let size = (try? zip.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        log.info("Collected debug info: \(size) bytes at \(zip.path)")
        return Collected(url: zip, size: size)
    }

    /// The app's subsystem, debug level included, plus the errors and faults that frameworks log
    /// inside this process, and whatever else the app asks for.
    static func streamPredicate(_ app: FeedbackApp) -> String {
        var predicate = #"subsystem BEGINSWITH ""# + app.logSubsystem + #"" OR (processIdentifier == "# + "\(getpid())"
            + " AND (messageType == error OR messageType == fault))"
        if let extra = app.recordingExtraPredicate {
            predicate += " OR (\(extra))"
        }
        return predicate
    }

    /// Streams every line of the app's subsystem, debug level included, plus the errors and faults
    /// that frameworks log inside the app, into `file`. Debug lines never reach the disk, so only a
    /// live stream sees them. `log stream` refuses a user who isn't an administrator.
    static func startRecording(_ app: FeedbackApp, to file: URL) throws -> Process {
        let predicate = streamPredicate(app)

        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: file.path, contents: nil)
        let errors = file.appendingPathExtension("err")
        fm.createFile(atPath: errors.path, contents: nil)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = ["stream", "--level", "debug", "--style", "compact", "--predicate", predicate]
        process.standardOutput = try FileHandle(forWritingTo: file)
        process.standardError = try FileHandle(forWritingTo: errors)
        try process.run()
        return process
    }

    /// Ends the recording, adds it to the zip as `reproduction.log`, and returns the new zip with
    /// the number of log lines recorded.
    static func finishRecording(_ app: FeedbackApp, process: Process, file: URL) throws -> (Collected, Int) {
        let fm = FileManager.default
        let errors = file.appendingPathExtension("err")
        defer {
            try? fm.removeItem(at: file)
            try? fm.removeItem(at: errors)
        }

        let exitedByItself = !process.isRunning
        if process.isRunning {
            process.terminate()
        }
        process.waitUntilExit()

        var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        // `log` opens with a line about the filter and a column header; entries start with a date.
        let lines = text.split(separator: "\n").count { $0.first?.isNumber == true }
        if exitedByItself, lines == 0 {
            let output = ((try? String(contentsOf: errors, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            throw RecordError.refused(output.isEmpty ? "log stream exited with status \(process.terminationStatus)" : output)
        }
        if text.utf8.count > maxLogBytes {
            text = "(older lines dropped to keep the newest \(maxLogBytes / 1_000_000) MB)\n" + String(text.utf8.suffix(maxLogBytes))!
        }
        save(text, as: recordingName, in: folder(app))
        return try (compress(folder(app), to: zipURL(app)), lines)
    }

    static func save(_ text: String, as name: String, in folder: URL) {
        do {
            try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        } catch {
            log.error("Could not write \(name): \(error)")
        }
    }

    // MARK: Main-thread parts

    @MainActor
    static func summary(_ app: FeedbackApp, span: TimeInterval = logWindow) -> String {
        #if DEBUG
            let configuration = "Debug"
        #else
            let configuration = "Release"
        #endif
        let launchedAgo = Date().timeIntervalSince(FeedbackKit.launchDate)

        var lines = [
            "\(app.name) \(FeedbackKit.version) (build \(FeedbackKit.build), \(configuration))",
            FeedbackKit.osDescription,
            "\(FeedbackKit.modelIdentifier)\(FeedbackKit.chip.map { ", \($0)" } ?? "")",
            "\(app.name) running for: \(String(format: "%.1f", launchedAgo / 3600)) h",
            "Mac awake for: \(String(format: "%.1f", ProcessInfo.processInfo.systemUptime / 3600)) h",
            "Collected: \(Date().ISO8601Format())",
            "Logs from the last: \(Int(span / 3600)) h",
            "Keep debug logs: \(FeedbackKeptLogs.status(of: app.name))",
        ]
        let extra = app.summaryLines()
        if !extra.isEmpty {
            lines.append("")
            lines += extra
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    static func isRedacted(_ key: String, pattern: String) -> Bool {
        key.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    @MainActor
    static func settingsPlist(_ app: FeedbackApp) -> String? {
        guard let id = Bundle.main.bundleIdentifier, var domain = UserDefaults.standard.persistentDomain(forName: id) else {
            return nil
        }
        for key in domain.keys where isRedacted(key, pattern: app.redactedSettings) {
            domain[key] = "redacted"
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: domain, format: .xml, options: 0) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    // MARK: Background parts

    /// This process's log since `since`: every line of the app's subsystem, plus errors and faults
    /// that frameworks logged inside the app. Debug lines are there only while the system keeps
    /// them. The newest `maxLogBytes` are kept.
    ///
    /// The window is in the predicate. On macOS 27 the store of the current process ignores both
    /// `.reverse` and the start position and hands every entry oldest first, so a read that stopped
    /// at the first entry older than `since` came back empty once the app had run longer than the
    /// window. The read takes the entries in whatever order they come and sorts them at the end.
    ///
    /// Oldest first, a read that stops at `timeLimit` is missing the lines from just before the
    /// report, which matter most: a week of debug lines takes about 30 s. The last
    /// `recentLogWindow` is then read again and the gap between the two parts is marked. The date
    /// in the predicate filters without skipping, so that second read costs one more pass over the
    /// whole log of the process, and only a read that stopped pays it.
    static func processLogs(subsystem: String, since: Date, timeLimit: TimeInterval = logTimeLimit) -> String {
        let store: OSLogStore
        do {
            store = try OSLogStore(scope: .currentProcessIdentifier)
        } catch {
            return "Could not open the log store: \(error)\n"
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"

        var first = LogRead()
        if let error = first.read(store, subsystem: subsystem, since: since, timeLimit: timeLimit, formatter: formatter) {
            return error
        }

        var notes: [String] = []
        var recent: LogRead?
        var gap: String?
        if first.stopped, first.oldestFirst, let last = first.kept.last {
            let from = max(last.date, Date().addingTimeInterval(-recentLogWindow))
            var second = LogRead()
            if second.read(store, subsystem: subsystem, since: from, timeLimit: timeLimit, formatter: formatter) == nil {
                // Lines at the same instant as the last line of the first read may be in both.
                let seen = Set(first.kept.filter { $0.date == last.date }.map(\.text))
                second.keep { $0.date > last.date || ($0.date == last.date && !seen.contains($0.text)) }
                if from > last.date {
                    gap = "(lines from \(formatter.string(from: last.date)) to \(formatter.string(from: from)) missing, the read stopped after \(Int(timeLimit)) seconds)"
                }
                if second.stopped {
                    notes.append("(stopped reading the last \(Int(recentLogWindow / 60)) minutes after \(Int(timeLimit)) seconds, newer lines missing)")
                }
                first.trim(toFit: maxLogBytes - second.bytes)
                recent = second
            }
        }

        if first.dropped || recent?.dropped == true {
            notes.append("(older lines dropped to keep the newest \(maxLogBytes / 1_000_000) MB)")
        }
        if first.stopped, recent == nil {
            notes.append(first.oldestFirst
                ? "(stopped reading after \(Int(timeLimit)) seconds, newer lines missing)"
                : "(stopped reading after \(Int(timeLimit)) seconds, older lines missing)")
        }
        var kept = first.kept.sorted { $0.date < $1.date }.map(\.text)
        if let gap {
            kept.append(gap)
        }
        if let recent {
            kept += recent.kept.sorted { $0.date < $1.date }.map(\.text)
        }
        return (notes + kept).joined(separator: "\n") + "\n"
    }

    /// The app's lines from the processes before this one, so a relaunch to get out of a problem
    /// doesn't lose the lines that led to it. Debug lines are there while "Keep debug logs" is on;
    /// otherwise a Release build has only info and up. `log show` writes into a file, since days of
    /// debug lines don't fit in memory, and the newest `maxLogBytes` are kept. It refuses a user who
    /// isn't an admin, and then this is nil.
    static func earlierRunsLog(subsystem: String, span: TimeInterval) -> String? {
        let predicate = #"subsystem BEGINSWITH ""# + subsystem + #"" AND processIdentifier != "# + "\(getpid())"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("feedback-earlier-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: file) }
        guard FileManager.default.createFile(atPath: file.path, contents: nil), let handle = try? FileHandle(forWritingTo: file) else {
            return nil
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = ["show", "--last", "\(max(1, Int(span / 60)))m", "--style", "compact", "--info", "--debug", "--predicate", predicate]
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        // A day of debug lines takes a few seconds to read; a month can take minutes.
        let deadline = Date().addingTimeInterval(min(180, 30 + span / 86400 * 10))
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        let stoppedEarly = process.isRunning
        if stoppedEarly {
            process.terminate()
        }
        process.waitUntilExit()
        try? handle.close()

        guard let read = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? read.close() }
        let size = (try? read.seekToEnd()) ?? 0
        let start = size > UInt64(maxLogBytes) ? size - UInt64(maxLogBytes) : 0
        try? read.seek(toOffset: start)
        var text = String(decoding: read.readDataToEndOfFile(), as: UTF8.self)
        guard text.split(separator: "\n", maxSplits: 2).count > 1 else { return nil }
        if start > 0 {
            text = "(older lines dropped to keep the newest \(maxLogBytes / 1_000_000) MB)\n" + text.drop { $0 != "\n" }.dropFirst()
        }
        if stoppedEarly {
            text = "(log show stopped after the time limit, the newest lines may be missing)\n" + text
        }
        return text
    }

    static func levelMark(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: "D"
        case .info: "I"
        case .notice: "N"
        case .error: "E"
        case .fault: "F"
        default: "-"
        }
    }

    /// The newest crash, hang and resource reports of this app from the last two weeks.
    static func copyCrashReports(into folder: URL) {
        let fm = FileManager.default
        let reports = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        let cutoff = Date().addingTimeInterval(-crashReportAge)
        let process = ProcessInfo.processInfo.processName
        guard let files = try? fm.contentsOfDirectory(at: reports, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return
        }
        let recent = files
            .filter { $0.lastPathComponent.hasPrefix(process) }
            .compactMap { url -> (URL, Date)? in
                guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date > cutoff else {
                    return nil
                }
                return (url, date)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(maxCrashReports)
        guard !recent.isEmpty else { return }

        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for (url, _) in recent {
            try? fm.copyItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
        }
    }

    private static let isTestRun = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
}

// MARK: - FeedbackLogSpan

/// How far back the logs in a report go.
enum FeedbackLogSpan: Int, CaseIterable, Identifiable {
    case hour = 1
    case sixHours = 6
    case day = 24
    case threeDays = 72
    case week = 168
    case month = 720

    var id: Int {
        rawValue
    }

    var seconds: TimeInterval {
        TimeInterval(rawValue) * 3600
    }

    var label: LocalizedStringResource {
        switch self {
        case .hour: "Last hour"
        case .sixHours: "Last 6 hours"
        case .day: "Last day"
        case .threeDays: "Last 3 days"
        case .week: "Last 7 days"
        case .month: "Last 30 days"
        }
    }

    var menuTitle: LocalizedStringResource {
        switch self {
        case .hour: "Logs from the last hour"
        case .sixHours: "Logs from the last 6 hours"
        case .day: "Logs from the last day"
        case .threeDays: "Logs from the last 3 days"
        case .week: "Logs from the last 7 days"
        case .month: "Logs from the last 30 days"
        }
    }
}

// MARK: - FeedbackChannel

enum FeedbackChannel: String {
    case email
    case discord
}

// MARK: - FeedbackKeptLogs

/// Has macOS keep the app's debug lines for a chosen time, for a problem that comes rarely and
/// can't be made to happen while the window is open.
///
/// The system log keeps debug lines only for a subsystem whose logging config says so, and only
/// root can change that config: logd ignores a config file that changes under it and reads it
/// through `log config` alone (checked on 2026-10-29). So turning this on asks for an administrator
/// password once, to install a small LaunchDaemon. The daemon turns the config on, then reads the
/// end time from a file that the app writes in Application Support, when the file changes
/// (`WatchPaths`) and once a minute. When the file says off or the time has passed, the daemon
/// resets the config and removes itself, whether or not the app is running. Turning it off early
/// or picking another time is a write to that file, with no password. The next report reads the
/// kept lines back with `log show --debug`, as far back as "Logs from" says.
@MainActor
final class FeedbackKeptLogs: ObservableObject {
    private init(app: FeedbackApp) {
        self.app = app
        duration = UserDefaults.standard.string(forKey: Self.durationKey(app.name)).flatMap(Duration.init(rawValue:)) ?? .week
    }

    enum Duration: String, CaseIterable, Identifiable {
        case hour = "1h"
        case day = "1d"
        case threeDays = "3d"
        case week = "7d"
        case twoWeeks = "14d"
        case month = "30d"
        case always

        var id: String {
            rawValue
        }

        var seconds: TimeInterval? {
            switch self {
            case .hour: 3600
            case .day: 86400
            case .threeDays: 3 * 86400
            case .week: 7 * 86400
            case .twoWeeks: 14 * 86400
            case .month: 30 * 86400
            case .always: nil
            }
        }

        var label: LocalizedStringResource {
            switch self {
            case .hour: "1 hour"
            case .day: "1 day"
            case .threeDays: "3 days"
            case .week: "7 days"
            case .twoWeeks: "14 days"
            case .month: "30 days"
            case .always: "Always"
            }
        }
    }

    /// The CLI's argument that makes it run `/bin/sh -c` with the rest of its arguments.
    static let daemonFlag = "--keep-debug-logs-daemon"

    let app: FeedbackApp

    /// `distantFuture` for Always, nil while off.
    @Published private(set) var until: Date?
    @Published private(set) var duration: Duration
    /// The password dialog is up.
    @Published private(set) var installing = false
    @Published private(set) var error: String?

    var isOn: Bool {
        until != nil
    }

    static func shared(_ app: FeedbackApp) -> FeedbackKeptLogs {
        if let logs = instances[app.name] {
            return logs
        }
        let logs = FeedbackKeptLogs(app: app)
        logs.refresh()
        instances[app.name] = logs
        return logs
    }

    /// Called once at launch, so the window and the summary show what the daemon is doing.
    static func resume(_ app: FeedbackApp) {
        shared(app).refresh()
    }

    /// Holds the end time: digits for a Unix time, `always`, or `off`. Written in place, never
    /// replaced, so `WatchPaths` keeps watching the same file.
    nonisolated static func controlFile(of appName: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/\(appName)/keep-debug-logs")
    }
    nonisolated static func label(of appName: String) -> String {
        "\(Bundle.main.bundleIdentifier ?? "com.lowtechguys.\(appName)").keep-debug-logs"
    }
    nonisolated static func daemonPlist(of appName: String) -> URL {
        URL(fileURLWithPath: "/Library/LaunchDaemons/\(label(of: appName)).plist")
    }
    /// The root-owned copy of `keptLogsProgram`. It is a copy so that the user can't swap the
    /// program of a root job, and so that moving or updating the app doesn't break the daemon.
    nonisolated static func daemonProgram(of appName: String) -> URL {
        URL(fileURLWithPath: "/Library/PrivilegedHelperTools/\(label(of: appName))")
    }
    /// What the control file asks for, when the daemon is there to do it.
    nonisolated static func until(of appName: String) -> Date? {
        guard FileManager.default.fileExists(atPath: daemonPlist(of: appName).path),
              let text = try? String(contentsOf: controlFile(of: appName), encoding: .utf8)
        else { return nil }
        let state = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if state == "always" {
            return .distantFuture
        }
        guard let seconds = TimeInterval(state), seconds > Date().timeIntervalSince1970 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// The line for `summary.txt`.
    nonisolated static func status(of appName: String) -> String {
        guard let until = until(of: appName) else { return "off" }
        return until == .distantFuture ? "on, until turned off" : "on until \(until.ISO8601Format())"
    }

    /// The administrator step: writes the daemon's plist from a here-document, so no file the user
    /// can change goes into a root job, and loads it.
    static func installScript(_ app: FeedbackApp) -> String {
        let label = label(of: app.name)
        let plist = daemonPlist(of: app.name).path
        let control = controlFile(of: app.name).path
        let subsystems = app.keptSubsystems.isEmpty ? [app.logSubsystem] : app.keptSubsystems
        let source = bundledProgram(app)
        let program = daemonProgram(of: app.name).path
        let shellArguments = ["-c", daemonScript, "keep-debug-logs", control, label, plist] + subsystems
        let job: [String: Any] = [
            "Label": label,
            "ProgramArguments": source == nil ? ["/bin/sh"] + shellArguments : [program, daemonFlag] + shellArguments,
            "WatchPaths": [control],
            "StartInterval": 60,
            "RunAtLoad": true,
            // Groups the daemon under the app in System Settings > General > Login Items. macOS
            // honours it only for a program signed by the app's team.
            "AssociatedBundleIdentifiers": [Bundle.main.bundleIdentifier].compactMap { $0 },
        ]
        let xml = (try? PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0))
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        let copyProgram = source.map { source in
            """
            /bin/mkdir -p /Library/PrivilegedHelperTools
            /bin/rm -f '\(program)'
            /bin/cp \(shellQuoted(source.path)) '\(program)'
            /usr/sbin/chown root:wheel '\(program)'
            /bin/chmod 755 '\(program)'
            """
        } ?? ""
        let shell = """
        set -e
        \(copyProgram)
        /bin/cat > '\(plist)' <<'FEEDBACK_KIT_PLIST'
        \(xml)
        FEEDBACK_KIT_PLIST
        /usr/sbin/chown root:wheel '\(plist)'
        /bin/chmod 644 '\(plist)'
        /bin/launchctl bootout 'system/\(label)' 2>/dev/null || true
        /bin/launchctl bootstrap system '\(plist)'
        """
        let prompt = String(localized: "\(app.name) wants to keep its debug logs.")
        return "do shell script \"\(appleScriptEscaped(shell))\" with prompt \"\(appleScriptEscaped(prompt))\" with administrator privileges without altering line endings"
    }

    func setOn(_ on: Bool) {
        error = nil
        if on {
            turnOn()
        } else {
            write(nil)
            until = nil
            log.info("Keep debug logs turned off")
        }
    }

    /// Picking a time while it is on starts that time from now.
    func choose(_ duration: Duration) {
        self.duration = duration
        UserDefaults.standard.set(duration.rawValue, forKey: Self.durationKey(app.name))
        guard isOn else { return }
        let until = end(of: duration)
        write(until)
        self.until = until
        scheduleRefresh()
    }

    /// "2 d 4 h left", or "Until turned off" for Always.
    func detail(at now: Date = Date()) -> String {
        guard let until, until != .distantFuture else {
            return String(localized: "Until turned off")
        }
        let minutes = max(1, Int(until.timeIntervalSince(now) / 60))
        return switch minutes {
        case 1440...: String(localized: "\(minutes / 1440) d \(minutes % 1440 / 60) h left")
        case 60...: String(localized: "\(minutes / 60) h \(minutes % 60) min left")
        default: String(localized: "\(minutes) min left")
        }
    }

    /// Reads the state back from the control file and the daemon.
    func refresh() {
        until = Self.until(of: app.name)
        scheduleRefresh()
    }

    private static var instances: [String: FeedbackKeptLogs] = [:]

    /// Run by launchd as root, with the control file, the label, the plist path and the subsystems.
    /// Only digits, `always` and `off` mean anything in the control file: the app's user can write
    /// it, so nothing read from it reaches a command.
    private static let daemonScript = """
    file="$1"; label="$2"; daemon="$3"; shift 3
    state=$(/usr/bin/head -c 32 "$file" 2>/dev/null | /usr/bin/tr -cd 'a-z0-9')
    now=$(/bin/date +%s)
    case "$state" in
        always) on=1 ;;
        "" | off | *[!0-9]*) on=0 ;;
        *) if [ "$state" -gt "$now" ]; then on=1; else on=0; fi ;;
    esac
    if [ "$on" = 1 ]; then
        for subsystem in "$@"; do
            [ -f "/Library/Preferences/Logging/Subsystems/$subsystem.plist" ] || /usr/bin/log config --subsystem "$subsystem" --mode "level:debug,persist:debug"
        done
        exit 0
    fi
    for subsystem in "$@"; do /usr/bin/log config --subsystem "$subsystem" --reset; done
    /bin/rm -f "$daemon" "/Library/PrivilegedHelperTools/$label"
    /bin/launchctl bootout "system/$label"
    """

    private var refreshTimer: Timer?

    private nonisolated static func durationKey(_ appName: String) -> String {
        "feedbackKeptLogsDuration-\(appName)"
    }

    /// The CLI to copy into place, when the app ships one.
    private static func bundledProgram(_ app: FeedbackApp) -> URL? {
        guard let name = app.keptLogsProgram else { return nil }
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(name)")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    private static func shellQuoted(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    private static func appleScriptEscaped(_ string: String) -> String {
        string.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func end(of duration: Duration) -> Date {
        duration.seconds.map { Date().addingTimeInterval($0) } ?? .distantFuture
    }

    private func write(_ until: Date?) {
        let file = Self.controlFile(of: app.name)
        let state = switch until {
        case nil: "off"
        case .distantFuture?: "always"
        case let until?: "\(Int(until.timeIntervalSince1970))"
        }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try state.write(to: file, atomically: false, encoding: .utf8)
        } catch {
            self.error = error.localizedDescription
            log.error("Could not write \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func turnOn() {
        let until = end(of: duration)
        // The daemon reads this as it loads, so it goes first.
        write(until)
        // A daemon from an older version runs `/bin/sh` and shows as "sh" in System Settings, so
        // it is installed again with the app's CLI.
        let outdated = Self.bundledProgram(app) != nil && !FileManager.default.fileExists(atPath: Self.daemonProgram(of: app.name).path)
        guard outdated || !FileManager.default.fileExists(atPath: Self.daemonPlist(of: app.name).path) else {
            self.until = until
            scheduleRefresh()
            return
        }

        installing = true
        let script = Self.installScript(app)
        Task {
            let result = await Task.detached { FeedbackKit.run("/usr/bin/osascript", ["-e", script], timeout: 300) }.value
            installing = false
            guard result.success else {
                write(nil)
                // -128 is the Cancel button of the password dialog.
                if !result.error.contains("-128") {
                    error = result.error.isEmpty ? String(localized: "the administrator step failed") : result.error
                    log.error("Could not install the debug log daemon: \(result.error, privacy: .public)")
                }
                refresh()
                return
            }
            log.info("Keeping debug logs until \(until == .distantFuture ? "turned off" : until.ISO8601Format(), privacy: .public)")
            refresh()
        }
    }

    /// Puts the window in step when the time is up. The daemon does the real work on its own.
    private func scheduleRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        guard let until, until != .distantFuture else { return }
        let timer = Timer(fire: until.addingTimeInterval(1), interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { self.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }
}

// MARK: - FeedbackUpload

/// Posts a report to the support dashboard's feedback endpoint. The key ships in every copy of
/// the app, so it only keeps drive-by spam out; the server also caps size and rate per IP.
enum FeedbackUpload {
    enum UploadError: LocalizedError {
        case unreachable(String)
        case server(String)

        var errorDescription: String? {
            switch self {
            case let .unreachable(detail): String(localized: "Couldn't reach the feedback server") + " (\(detail))"
            case let .server(message): message
            }
        }
    }

    struct Response: Decodable {
        let ok: Bool
        let id: String?
        let error: String?
    }

    /// The server refuses a body over 25 MB; this leaves room for the form fields.
    static let maxBytes = 24_500_000

    /// Returns the reference the server gave the submission.
    @MainActor
    static func send(_ app: FeedbackApp, channel: FeedbackChannel, message: String, email: String, dump: URL?) async throws -> String {
        var fields = app.uploadFields()
        fields.merge([
            "channel": channel.rawValue,
            "app": app.name,
            "version": FeedbackKit.version,
            "os": FeedbackKit.osDescription,
            "machine": FeedbackKit.modelIdentifier,
            "email": email,
            "message": message,
        ]) { _, kit in kit }

        let boundary = "feedback-\(UUID().uuidString)"
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        if let dump {
            let data = try Data(contentsOf: dump)
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"dump\"; filename=\"\(dump.lastPathComponent)\"\r\nContent-Type: application/zip\r\n\r\n".utf8))
            body.append(data)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: app.endpoint, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(app.key, forHTTPHeaderField: "X-Feedback-Key")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.upload(for: request, from: body)
        } catch {
            log.error("Feedback upload failed: \(error)")
            throw UploadError.unreachable(error.localizedDescription)
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let decoded = try? JSONDecoder().decode(Response.self, from: data)
        guard let decoded, decoded.ok, let id = decoded.id else {
            let message = decoded?.error ?? String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            log.error("Feedback server answered \(status): \(message)")
            throw UploadError.server(message.isEmpty ? "HTTP \(status)" : message)
        }
        log.info("Feedback sent through \(channel.rawValue) as \(id)")
        return id
    }
}

// MARK: - FeedbackModel

@MainActor
final class FeedbackModel: ObservableObject {
    init(app: FeedbackApp) {
        self.app = app
        let saved = UserDefaults.standard.string(forKey: Self.emailKey) ?? ""
        email = saved.isEmpty ? (app.defaultEmail() ?? "") : saved
        openDiscord = { app.openDiscord() }
    }

    enum Phase: Equatable {
        case editing
        case sending
        /// The reference is nil for a Discord message sent without debug info, which never
        /// reaches the server.
        case sent(id: String?)
        case failed(String)
    }

    enum Recording: Equatable {
        case idle
        case recording(remaining: Int)
        case saving
        case done(seconds: Int, lines: Int)
        case failed(String)
    }

    /// The reply address typed in the window, offered again the next time it opens.
    static let emailKey = "feedbackEmail"

    let app: FeedbackApp

    @Published var channel: FeedbackChannel = .email
    @Published var message = ""
    @Published var email: String
    @Published var attachDebugInfo = true
    /// Files and things picked to go with the report.
    @Published var attachments: [FeedbackItem] = []
    /// How far back the logs go. Picking another span collects them again.
    @Published var logSpan: FeedbackLogSpan = .sixHours
    @Published var dump: FeedbackDump.Collected?
    @Published var collecting = false
    @Published var collectError: String?
    @Published var recording: Recording = .idle
    @Published var phase: Phase = .editing
    /// The channel of the last send, which picks the done screen.
    @Published var sentChannel: FeedbackChannel = .email
    /// Replaceable, so a test send doesn't open a browser tab.
    var openDiscord: @MainActor () -> Void

    var trimmedMessage: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var trimmedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var emailValid: Bool {
        trimmedEmail.contains(#/^[^@\s]+@[^@\s]+\.[^@\s]+$/#)
    }

    var isRecording: Bool {
        switch recording {
        case .recording, .saving: true
        default: false
        }
    }

    var attachmentsSize: Int {
        attachments.reduce(0) { $0 + $1.filesSize }
    }

    /// The zip can't shrink photos and videos much, so their size counts in full.
    var overLimit: Bool {
        attachDebugInfo && (dump?.size ?? 0) + attachmentsSize > FeedbackUpload.maxBytes
    }

    var canSend: Bool {
        guard phase != .sending, !(attachDebugInfo && (collecting || isRecording)), !overLimit else {
            return false
        }
        switch channel {
        case .email:
            return !trimmedMessage.isEmpty && emailValid
        case .discord:
            return true
        }
    }

    var versionLine: String {
        "\(app.name) \(FeedbackKit.version) · macOS \(FeedbackKit.osVersion)"
    }

    func toggle(_ item: FeedbackItem, kind: String) {
        if let index = attachments.firstIndex(of: item) {
            attachments.remove(at: index)
        } else {
            var item = item
            item.kind = kind
            attachments.append(item)
        }
    }

    func remove(_ item: FeedbackItem) {
        attachments.removeAll { $0 == item }
    }

    /// Folders are left out: a folder's contents can't be judged from here.
    func addFiles(_ urls: [URL]) {
        attachDebugInfo = true
        for url in urls.map(FeedbackItem.realURL) {
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            var item = FeedbackItem.file(url)
            item.kind = String(localized: "Files")
            guard !isFolder, !attachments.contains(item) else { continue }
            attachments.append(item)
        }
    }

    func collect() {
        guard !collecting, !isRecording else { return }
        collecting = true
        collectError = nil
        // A recording that finished stays in the new collection; any other state starts over.
        var keepRecording = false
        if case .done = recording {
            keepRecording = true
        } else {
            recording = .idle
        }
        let span = logSpan.seconds
        Task {
            defer { collecting = false }
            do {
                dump = try await FeedbackDump.collect(app, span: span, keepRecording: keepRecording)
            } catch {
                log.error("Could not collect debug info: \(error)")
                collectError = error.localizedDescription
            }
        }
    }

    /// Records the app's live log for 30 seconds while the user makes the problem happen, then
    /// adds it to the zip. The stream always ends within those 30 seconds, even when the window
    /// closes first.
    func startRecording() {
        guard dump != nil, !collecting, !isRecording else { return }
        let app = app
        let file = FeedbackDump.workDir(app).appendingPathComponent(FeedbackDump.recordingName)
        let process: Process
        do {
            process = try FeedbackDump.startRecording(app, to: file)
        } catch {
            log.error("Could not start recording: \(error)")
            recording = .failed(error.localizedDescription)
            return
        }

        let started = Date()
        recording = .recording(remaining: FeedbackDump.recordingSeconds)
        recordingTask = Task {
            for remaining in stride(from: FeedbackDump.recordingSeconds, to: 0, by: -1) {
                recording = .recording(remaining: remaining)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled || !process.isRunning {
                    break
                }
            }
            recording = .saving
            do {
                let (collected, lines) = try await Task.detached(priority: .userInitiated) {
                    try FeedbackDump.finishRecording(app, process: process, file: file)
                }.value
                dump = collected
                recording = .done(seconds: Int(Date().timeIntervalSince(started).rounded()), lines: lines)
            } catch {
                log.error("Could not record: \(error)")
                recording = .failed(error.localizedDescription)
            }
        }
    }

    func stopRecording() {
        recordingTask?.cancel()
    }

    func send() {
        guard canSend else { return }
        let channel = channel
        let message = trimmedMessage
        let email = trimmedEmail
        let dumpURL = attachDebugInfo ? dump?.url : nil
        let attachments = attachDebugInfo ? attachments : []
        if emailValid {
            UserDefaults.standard.set(email, forKey: Self.emailKey)
        }

        guard channel == .email || dumpURL != nil else {
            sentChannel = channel
            phase = .sent(id: nil)
            copyDiscordMessage(id: nil)
            return
        }

        phase = .sending
        Task {
            do {
                var dumpURL = dumpURL
                if dumpURL != nil, !attachments.isEmpty {
                    dumpURL = try await FeedbackDump.addAttachments(app, attachments).url
                }
                let id = try await FeedbackUpload.send(app, channel: channel, message: message, email: email, dump: dumpURL)
                sentChannel = channel
                phase = .sent(id: id)
                // Discord opens from its own button on the done screen: opening it here took
                // people to a browser while the upload had only just finished (LF-NJXDS7).
                if channel == .discord {
                    copyDiscordMessage(id: id)
                }
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// What the user pastes in Discord: one line that identifies the build and the debug info,
    /// then their own text.
    func discordMessage(id: String?) -> String {
        var head = "**\(app.name) \(FeedbackKit.version)** on \(FeedbackKit.osDescription), \(FeedbackKit.modelIdentifier)"
        if let id {
            head += " · debug info \(id)"
        }
        return trimmedMessage.isEmpty ? head : "\(head)\n\(trimmedMessage)"
    }

    func copyDiscordMessage(id: String?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(discordMessage(id: id), forType: .string)
    }

    private var recordingTask: Task<Void, Never>?

}

// MARK: - FeedbackHeader

struct FeedbackHeader: View {
    var systemImage: String
    var tint: Color
    var title: LocalizedStringResource
    var subtitle: LocalizedStringResource

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SwiftUI.Image(systemName: systemImage)
                .font(.system(size: 26))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title2.bold())
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.top, 42)
        .padding(.bottom, 20)
    }
}

// MARK: - FeedbackQuote

/// The copied Discord message as Discord shows a quote: a bar on the left, the markdown rendered.
struct FeedbackQuote: View {
    let markdown: String
    var accent: Color

    var rendered: AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }

    var body: some View {
        HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(accent)
                .frame(width: 4)
            Text(rendered)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

let DISCORD_BLURPLE = Color(red: 0x58 / 255, green: 0x65 / 255, blue: 0xF2 / 255)

// MARK: - FeedbackView

struct FeedbackView: View {
    @ObservedObject var model: FeedbackModel

    var close: () -> Void

    var app: FeedbackApp {
        model.app
    }

    var sendLabel: LocalizedStringResource {
        switch model.channel {
        case .email:
            "Send feedback"
        case .discord:
            model.attachDebugInfo ? "Upload debug info" : "Copy message"
        }
    }

    var recordingTitle: LocalizedStringResource {
        switch model.recording {
        case .idle, .recording, .saving: "Reproduce the issue"
        case .done: "Debug logs attached"
        case .failed: "Couldn't collect logs"
        }
    }

    var recordingDetail: LocalizedStringResource {
        switch model.recording {
        case .idle: "Collects \(FeedbackDump.recordingSeconds) seconds of detailed logs. Try to reproduce the issue after clicking Collect."
        case let .recording(remaining): "Collecting · \(remaining) s left"
        case .saving: "Adding the logs"
        case let .done(seconds, lines): "\(seconds) seconds · \(FeedbackKit.spaced(lines)) lines"
        case let .failed(error): "\(error)"
        }
    }

    var body: some View {
        Group {
            if case let .sent(id) = model.phase {
                done(id: id)
            } else {
                form
            }
        }
        // The window follows this height: the hosting window lets the content size it.
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    var form: some View {
        VStack(spacing: 0) {
            header(systemImage: "bubble.left.and.text.bubble.right.fill", tint: app.accent, title: "Send feedback", subtitle: "\(model.versionLine)")
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    channelCard(.email, title: "Email", subtitle: "Private conversation") { selected in
                        SwiftUI.Image(systemName: "envelope.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(selected ? app.accent : Color.secondary)
                    }
                    channelCard(.discord, title: "Discord", subtitle: "Public #\(app.discordChannel) channel, debug info stays private") { selected in
                        app.discordIcon
                            .resizable()
                            .scaledToFit()
                            .frame(width: 22, height: 22)
                            .foregroundStyle(selected ? DISCORD_BLURPLE : Color.secondary)
                    }
                }
                messageEditor
                if model.channel == .email {
                    replyField
                }
                debugInfoRow
                if case let .failed(error) = model.phase {
                    Label {
                        Text(verbatim: error)
                    } icon: {
                        SwiftUI.Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .font(.callout)
                    .foregroundStyle(.red)
                }
            }
            .padding(24)
            Divider()
            footer
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in model.addFiles([url]) }
                }
            }
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(app.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
    }

    /// Grows with the text up to 320 points, then scrolls. An invisible copy of the text, laid out
    /// with the editor's insets, gives the height; the editor sits over it.
    var messageEditor: some View {
        Text(model.message.isEmpty ? " " : model.message + "\n")
            .font(.body)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 110, maxHeight: 320, alignment: .topLeading)
            .opacity(0)
            .accessibilityHidden(true)
            .overlay(alignment: .topLeading) {
                TextEditor(text: $model.message)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(8)
            }
            .overlay(alignment: .topLeading) {
                if model.message.isEmpty {
                    Text(app.messagePlaceholder)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
    }

    var replyField: some View {
        HStack(spacing: 10) {
            Text("Reply to")
            SwiftUI.TextField("email address", text: $model.email)
                .textFieldStyle(.roundedBorder)
                .emailContentType()
        }
    }

    var debugInfoRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            debugInfoToggle
            if model.attachDebugInfo {
                recordingRow
                FeedbackAttachmentsRow(model: model)
            }
            FeedbackKeptLogsRow(logs: .shared(app))
        }
    }

    var debugInfoToggle: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle(isOn: $model.attachDebugInfo) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Attach debug info")
                    Group {
                        if model.collecting {
                            Text("Collecting…")
                        } else if let error = model.collectError {
                            Text("Couldn't collect debug info: \(error)")
                        } else if let dump = model.dump {
                            Text("\(Text(app.debugInfoContents)) · \(dump.sizeText)")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    if model.attachDebugInfo {
                        logSpanMenu
                    }
                }
            }
            .toggleStyle(.checkbox)
            Spacer()
            if model.collectError != nil {
                SwiftUI.Button("Try again") { model.collect() }
            } else {
                SwiftUI.Button("Show in Finder") {
                    if let url = model.dump?.url {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                .disabled(model.dump == nil || model.isRecording)
            }
        }
    }

    var logSpanMenu: some View {
        Menu {
            Picker(selection: Binding(get: { model.logSpan }, set: { span in
                guard span != model.logSpan else { return }
                model.logSpan = span
                model.collect()
            })) {
                ForEach(FeedbackLogSpan.allCases) { span in
                    Text(span.label).tag(span)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 3) {
                Text(model.logSpan.menuTitle)
                SwiftUI.Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.collecting || model.isRecording)
        .padding(.top, 2)
    }

    /// 30 seconds of the app's live log, debug lines included, taken while the user reproduces the
    /// issue.
    var recordingRow: some View {
        // 14 + 7 puts the text under the checkbox's label.
        HStack(alignment: .top, spacing: 7) {
            recordingIcon
                .font(.system(size: 14))
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(recordingTitle)
                Text(recordingDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            recordingButton
        }
    }

    @ViewBuilder
    var recordingIcon: some View {
        switch model.recording {
        case .idle:
            SwiftUI.Image(systemName: "doc.text.magnifyingglass").foregroundStyle(.secondary)
        case .recording, .saving:
            ProgressView().controlSize(.mini)
        case .done:
            SwiftUI.Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            SwiftUI.Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    var recordingButton: some View {
        switch model.recording {
        case .idle:
            SwiftUI.Button("Collect") { model.startRecording() }
                .disabled(model.dump == nil || model.collecting)
        case .recording:
            SwiftUI.Button("Stop") { model.stopRecording() }
        case .saving:
            SwiftUI.Button("Stop") {}
                .disabled(true)
        case .done:
            SwiftUI.Button("Collect again") { model.startRecording() }
        case .failed:
            SwiftUI.Button("Try again") { model.startRecording() }
        }
    }

    var footer: some View {
        HStack(spacing: 10) {
            if model.phase == .sending {
                ProgressView().controlSize(.small)
                Text("Sending…").foregroundStyle(.secondary)
            }
            Spacer()
            SwiftUI.Button("Cancel") { close() }
                .keyboardShortcut(.cancelAction)
            SwiftUI.Button(sendLabel) { model.send() }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canSend)
        }
        .padding(16)
    }

    @ViewBuilder
    func header(systemImage: String, tint: Color, title: LocalizedStringResource, subtitle: LocalizedStringResource) -> some View {
        let content = FeedbackHeader(systemImage: systemImage, tint: tint, title: title, subtitle: subtitle)
        if let custom = app.header {
            custom(content)
        } else {
            content
        }
    }

    func channelCard(
        _ channel: FeedbackChannel,
        title: LocalizedStringResource,
        subtitle: LocalizedStringResource,
        @ViewBuilder icon: (Bool) -> some View
    ) -> some View {
        let selected = model.channel == channel
        return SwiftUI.Button {
            model.channel = channel
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                icon(selected)
                    .frame(height: 24, alignment: .bottomLeading)
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? app.accent.opacity(0.14) : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? app.accent : Color.clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    func done(id: String?) -> some View {
        VStack(spacing: 0) {
            header(
                systemImage: "checkmark.circle.fill",
                tint: .green,
                title: model.sentChannel == .email ? "Feedback sent" : "Ready for Discord",
                subtitle: id.map { LocalizedStringResource("Reference \($0)") } ?? "\(model.versionLine)"
            )
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                if model.sentChannel == .email {
                    Text("Replies are sent to \(model.trimmedEmail)")
                } else {
                    step(1, "Open #\(app.discordChannel) on the \(app.discordServer) server") {
                        SwiftUI.Button {
                            model.openDiscord()
                        } label: {
                            Label {
                                Text("Open Discord")
                            } icon: {
                                app.discordIcon.resizable().scaledToFit().frame(width: 15, height: 15)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(DISCORD_BLURPLE)
                    }
                    step(2, "Paste the message (⌘V) and send it") {
                        SwiftUI.Button("Copy again") { model.copyDiscordMessage(id: id) }
                    }
                    FeedbackQuote(markdown: model.discordMessage(id: id), accent: app.accent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            Divider()
            HStack {
                Spacer()
                SwiftUI.Button("Done") { close() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
    }

    func step(_ number: Int, _ text: LocalizedStringResource, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: "\(number)")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(0.08)))
            Text(text)
            Spacer()
            action()
        }
    }

    @State private var dropTargeted = false

}

private extension View {
    /// Address autofill, which macOS offers from 14 on.
    @ViewBuilder
    func emailContentType() -> some View {
        if #available(macOS 14, *) {
            textContentType(.emailAddress)
        } else {
            self
        }
    }
}

// MARK: - FeedbackAttachmentsRow

/// "Add to the report": a button for each kind of thing the app lists, then "Files…", and the
/// picks as chips under them. Files dropped anywhere on the window land here too.
struct FeedbackAttachmentsRow: View {
    @ObservedObject var model: FeedbackModel

    var sizeLine: String {
        let count = String(counting: model.attachments.count, "\(model.attachments.count) added")
        let size = model.attachmentsSize
        var parts = [count]
        if size > 0 {
            parts.append(FeedbackKit.sizeText(size))
        }
        if model.overLimit {
            parts.append(String(localized: "over the 25 MB limit"))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add to the report")
                .font(.callout)
                .foregroundStyle(.secondary)
            FeedbackFlowLayout(spacing: 6) {
                ForEach(model.app.pickers) { picker in
                    FeedbackPickerButton(picker: picker, model: model)
                }
                FeedbackPill(title: "Files…", symbol: "paperclip") {
                    chooseFiles()
                }
            }
            if !model.attachments.isEmpty {
                FeedbackFlowLayout(spacing: 6) {
                    ForEach(model.attachments) { item in
                        FeedbackChip(item: item, accent: model.app.accent) { model.remove(item) }
                    }
                }
                .padding(.top, 2)
                Text(verbatim: sizeLine)
                    .font(.caption)
                    .foregroundStyle(model.overLimit ? Color.red : Color.secondary)
            }
        }
        // 14 + 7 lines it up with the text of the rows above, like the Collect row.
        .padding(.leading, 21)
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            MainActor.assumeIsolated { model.addFiles(urls) }
        }
    }
}

// MARK: - FeedbackPickerButton

struct FeedbackPickerButton: View {
    let picker: FeedbackPicker

    @ObservedObject var model: FeedbackModel

    var count: Int {
        let kind = String(localized: picker.title)
        return model.attachments.count { $0.kind == kind }
    }

    var body: some View {
        FeedbackPill(title: picker.title, symbol: picker.symbol, chevron: true, count: count) {
            open.toggle()
        }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            FeedbackPickerList(picker: picker, model: model)
        }
    }

    @State private var open = false

}

// MARK: - FeedbackPill

struct FeedbackPill: View {
    var title: LocalizedStringResource
    var symbol: String
    var chevron = false
    var count = 0
    var action: () -> Void

    var body: some View {
        SwiftUI.Button(action: action) {
            HStack(spacing: 5) {
                SwiftUI.Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(title)
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.12)))
                }
                if chevron {
                    SwiftUI.Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.primary.opacity(hovered ? 0.1 : 0.06)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }

    @State private var hovered = false

}

// MARK: - FeedbackPickerList

/// The searchable list under a picker button. A click adds the item or takes it out again.
struct FeedbackPickerList: View {
    /// The items are read here, before the popover takes its size from the list.
    init(picker: FeedbackPicker, model: FeedbackModel) {
        self.picker = picker
        self.model = model
        _items = State(initialValue: picker.items())
    }

    @ObservedObject var model: FeedbackModel

    let picker: FeedbackPicker

    var kind: String {
        String(localized: picker.title)
    }

    var shown: [FeedbackItem] {
        guard !search.isEmpty else { return items }
        return items.filter { "\($0.title) \($0.subtitle ?? "")".localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if items.count > 6 {
                HStack(spacing: 6) {
                    SwiftUI.Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search", text: $search)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                Divider()
            }
            if shown.isEmpty {
                Text("Nothing to add")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(24)
            } else if shown.count <= 7 {
                VStack(spacing: 1) {
                    ForEach(shown) { item in
                        row(item)
                    }
                }
                .padding(6)
            } else {
                // A scroll view has no height of its own, and the popover takes the height of
                // what it shows.
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(shown) { item in
                            row(item)
                        }
                    }
                    .padding(6)
                }
                .frame(height: 340)
            }
        }
        .frame(width: 340)
    }

    func row(_ item: FeedbackItem) -> some View {
        let added = model.attachments.contains(item)
        return SwiftUI.Button {
            model.toggle(item, kind: kind)
        } label: {
            HStack(spacing: 10) {
                FeedbackItemIcon(item: item, size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let subtitle = item.subtitle {
                        Text(verbatim: subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                SwiftUI.Image(systemName: added ? "checkmark.circle.fill" : "plus.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(added ? model.app.accent : Color.secondary.opacity(hovered == item.id ? 1 : 0.5))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hovered == item.id ? Color.primary.opacity(0.07) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hovered = item.id
            } else if hovered == item.id {
                hovered = nil
            }
        }
        .accessibilityAddTraits(added ? .isSelected : [])
    }

    @State private var items: [FeedbackItem]
    @State private var search = ""
    @State private var hovered: String?

}

// MARK: - FeedbackItemIcon

struct FeedbackItemIcon: View {
    let item: FeedbackItem
    var size: CGFloat

    var body: some View {
        if let icon = item.icon {
            SwiftUI.Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            SwiftUI.Image(systemName: item.symbol)
                .font(.system(size: size * 0.62))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}

// MARK: - FeedbackChip

struct FeedbackChip: View {
    let item: FeedbackItem
    var accent: Color
    var remove: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            FeedbackItemIcon(item: item, size: 15)
            Text(verbatim: Self.short(item.title))
                .lineLimit(1)
            SwiftUI.Button(action: remove) {
                SwiftUI.Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(String(localized: "Remove"))
        }
        .font(.callout)
        .padding(.leading, 7)
        .padding(.trailing, 5)
        .padding(.vertical, 4)
        .background(Capsule().fill(accent.opacity(0.12)))
        .overlay(Capsule().strokeBorder(accent.opacity(0.35)))
        .help(item.subtitle.map { "\(item.title)\n\($0)" } ?? item.title)
    }

    static func short(_ title: String) -> String {
        guard title.count > 34 else { return title }
        return "\(title.prefix(18))…\(title.suffix(14))"
    }
}

// MARK: - FeedbackFlowLayout

/// Lays its views out in rows, starting a new row when the next one doesn't fit.
struct FeedbackFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var row: CGFloat = 0
        var widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += row + spacing
                row = 0
            }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += row + spacing
                row = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

// MARK: - FeedbackKeptLogsRow

struct FeedbackKeptLogsRow: View {
    @ObservedObject var logs: FeedbackKeptLogs

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle(isOn: Binding(get: { logs.isOn }, set: { logs.setOn($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep debug logs")
                    Group {
                        if logs.installing {
                            Text("Waiting for the administrator password")
                        } else if let error = logs.error {
                            Text("Couldn't keep logs: \(error)")
                        } else if logs.isOn {
                            TimelineView(.periodic(from: .now, by: 30)) { context in
                                Text(verbatim: logs.detail(at: context.date))
                            }
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(logs.installing)
            .help(logs.isOn ? "" : String(localized: "Asks for an administrator password"))
            Spacer()
            Picker(selection: Binding(get: { logs.duration }, set: { logs.choose($0) })) {
                ForEach(FeedbackKeptLogs.Duration.allCases) { duration in
                    Text(duration.label).tag(duration)
                }
            } label: {
                Text("Keep for")
            }
            .labelsHidden()
            .fixedSize()
        }
    }
}

// MARK: - FeedbackWindow

/// A plain window for `FeedbackView`, for an app without a panel style of its own. It sizes
/// itself to the content and collects the debug info as it opens.
@MainActor
final class FeedbackWindow: NSObject, NSWindowDelegate {
    init(app: FeedbackApp) {
        self.app = app
        model = FeedbackModel(app: app)
    }

    let app: FeedbackApp
    private(set) var model: FeedbackModel

    /// The window takes the view's height and follows it. The view is the content view itself,
    /// with no safe area: the header already pads itself under the transparent title bar. An
    /// `NSHostingController` sized by `preferredContentSize` crashed Clop as the window opened,
    /// in AppKit's check for an endless constraints loop (the controller's size and the window's
    /// kept changing each other), and it added the title bar's inset over the header's padding.
    static func makeWindow(model: FeedbackModel, close: @escaping () -> Void) -> NSWindow {
        let hosting = NSHostingView(rootView: FeedbackView(model: model, close: close).ignoresSafeArea())
        if #available(macOS 13.3, *) {
            hosting.safeAreaRegions = []
        }
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "Send feedback")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        return window
    }

    /// A `channel` from a feedback URL also switches a window that is already open.
    func show(channel: FeedbackChannel? = nil) {
        defer {
            if let channel {
                model.channel = channel
            }
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        }
        guard window == nil else { return }

        model = FeedbackModel(app: app)
        let window = Self.makeWindow(model: model, close: { [weak self] in self?.window?.close() })
        window.delegate = self
        window.center()
        self.window = window
        model.collect()
    }

    func windowWillClose(_: Notification) {
        window = nil
    }

    private var window: NSWindow?
}

// MARK: - FeedbackMenu

/// The "Contact the developer" submenu: the feedback window, the web contact form and Discord.
enum FeedbackMenu {
    struct Action {
        let title: LocalizedStringResource
        let symbol: String
        let perform: @MainActor () -> Void
    }

    final class BlockItem: NSMenuItem {
        init(_ title: String, _ block: @escaping @MainActor () -> Void) {
            self.block = block
            super.init(title: title, action: #selector(run), keyEquivalent: "")
            target = self
        }

        @available(*, unavailable)
        required init(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        let block: @MainActor () -> Void

        /// Menu actions arrive on the main thread.
        @objc func run() {
            MainActor.assumeIsolated { block() }
        }
    }

    /// For apps whose menus use an item type of their own.
    static func actions(_ app: FeedbackApp, sendDebugData: @escaping @MainActor () -> Void) -> [Action] {
        [Action(title: "Send debug data…", symbol: "ladybug", perform: sendDebugData)]
            + (app.permissions.isEmpty ? [] : [Action(title: "Permissions…", symbol: "lock.shield", perform: { PermissionsWindow.show(app) })])
            + [
                Action(title: "Contact form", symbol: "envelope", perform: { NSWorkspace.shared.open(app.contactForm()) }),
                Action(title: "Discord channel", symbol: "bubble.left.and.bubble.right", perform: { app.openDiscord() }),
            ]
    }

    /// A "Contact the developer" item with the three actions in its submenu.
    static func contactItem(_ app: FeedbackApp, sendDebugData: @escaping @MainActor () -> Void) -> NSMenuItem {
        let title = String(localized: "Contact the developer")
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        for action in actions(app, sendDebugData: sendDebugData) {
            menu.addItem(BlockItem(String(localized: action.title), action.perform))
        }
        item.submenu = menu
        return item
    }

}

// MARK: - Permissions

//  The Permissions window: every permission the app asks macOS for, what the app uses it for,
//  what stops working without it, and its state now, with the button that fixes it. The app
//  describes its rows in `FeedbackApp.permissions`, the window opens from "Permissions…" in the
//  Contact the developer menu and from `<scheme>://permissions[?highlight=<row id>]`.
//
//  Each state comes from the public API of the permission where there is one. Accessibility,
//  Screen Recording, Full Disk Access, Files & Folders and Local Network have no way to tell
//  "never asked" apart from "refused" without asking, so those rows say Not asked until the app
//  or this window asked once (`PermissionsKit.markAsked`, or the row's `wasAsked`).

import AVFoundation
import CoreBluetooth
import CoreLocation
import EventKit
import Network
import Photos
import ServiceManagement
import UserNotifications

/// What a row is about. The TCC kinds take their name from the System Settings pane of the
/// running macOS (`PermissionsKit.paneName`).
enum PermissionKind: String {
    case accessibility, screenRecording, systemAudioRecording, microphone, automation
    case fullDiskAccess, filesAndFolders, localNetwork, locationServices, bluetooth
    case calendars, photos, notifications, appManagement
    case administratorPassword, administratorAccount, keychainItem
    /// A switch the app owns: launch at login, keep debug logs, a background task.
    case launchAtLogin, keepDebugLogs, backgroundTask
    /// A helper or task that needs no permission.
    case helper

    var symbol: String {
        switch self {
        case .accessibility: "accessibility"
        case .screenRecording: "rectangle.dashed.badge.record"
        case .systemAudioRecording: "waveform"
        case .microphone: "mic"
        case .automation: "gearshape.2"
        case .fullDiskAccess: "internaldrive"
        case .filesAndFolders: "folder"
        case .localNetwork: "network"
        case .locationServices: "location"
        case .bluetooth: "antenna.radiowaves.left.and.right"
        case .calendars: "calendar"
        case .photos: "photo.on.rectangle"
        case .notifications: "bell"
        case .appManagement: "square.grid.2x2"
        case .administratorPassword: "lock"
        case .administratorAccount: "person.crop.circle"
        case .keychainItem: "key"
        case .launchAtLogin: "power"
        case .keepDebugLogs: "doc.text"
        case .backgroundTask: "clock.arrow.circlepath"
        case .helper: "terminal"
        }
    }

    /// The tile colour of the approved mockup. The glyph gets it mixed with the secondary text
    /// colour and the tile gets it at 11%, so no tile reads as a saturated colour.
    var tint: NSColor {
        func hex(_ v: Int) -> NSColor {
            NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        return switch self {
        case .accessibility, .localNetwork, .locationServices, .bluetooth: hex(0x0A7CFF)
        case .screenRecording, .systemAudioRecording, .calendars, .notifications: hex(0xE5364F)
        case .microphone, .photos: hex(0xF08A00)
        case .filesAndFolders: hex(0x1B9CF2)
        case .appManagement: hex(0x5856D6)
        case .automation: hex(0x6E6E76)
        default: hex(0x7C7C84)
        }
    }

    /// The anchor of the Privacy & Security pane.
    var privacyAnchor: String? {
        switch self {
        case .accessibility: "Privacy_Accessibility"
        case .screenRecording: "Privacy_ScreenCapture"
        case .systemAudioRecording: "Privacy_AudioCapture"
        case .microphone: "Privacy_Microphone"
        case .automation: "Privacy_Automation"
        case .fullDiskAccess: "Privacy_AllFiles"
        case .filesAndFolders: "Privacy_FilesAndFolders"
        case .localNetwork: "Privacy_LocalNetwork"
        case .locationServices: "Privacy_LocationServices"
        case .bluetooth: "Privacy_Bluetooth"
        case .calendars: "Privacy_Calendars"
        case .photos: "Privacy_Photos"
        case .appManagement: "Privacy_AppBundles"
        default: nil
        }
    }
}

/// What a row's pill says.
enum PermissionState: Equatable {
    case allowed, denied, notAsked
    /// A pill with no button: "Asked each time", "Asked on first use", "No permission",
    /// "Administrator", "Standard account".
    case info(LocalizedStringResource, good: Bool = false)
    /// A switch the app owns.
    case toggle(on: Bool)
    case unknown

    static func == (lhs: PermissionState, rhs: PermissionState) -> Bool {
        switch (lhs, rhs) {
        case (.allowed, .allowed), (.denied, .denied), (.notAsked, .notAsked), (.unknown, .unknown): true
        case let (.info(a, ga), .info(b, gb)): a.key == b.key && ga == gb
        case let (.toggle(a), .toggle(b)): a == b
        default: false
        }
    }
}

/// One row of the window, described by the app.
struct PermissionRow: Identifiable {
    enum Section: CaseIterable {
        case required, optional, accounts, background

        var title: LocalizedStringResource {
            switch self {
            case .required: "Required"
            case .optional: "Optional"
            case .accounts: "Passwords and accounts"
            case .background: "Background"
            }
        }

        var symbol: String {
            switch self {
            case .required: "exclamationmark.shield.fill"
            case .optional: "switch.2"
            case .accounts: "key.horizontal"
            case .background: "clock.arrow.circlepath"
            }
        }

        /// The approved mockup's section hues: terracotta, slate blue, ochre, stone.
        var tint: NSColor {
            switch self {
            case .required: NSColor(srgbRed: 0.74, green: 0.35, blue: 0.23, alpha: 1)
            case .optional: NSColor(srgbRed: 0.24, green: 0.43, blue: 0.63, alpha: 1)
            case .accounts: NSColor(srgbRed: 0.53, green: 0.41, blue: 0.23, alpha: 1)
            case .background: NSColor(srgbRed: 0.45, green: 0.43, blue: 0.37, alpha: 1)
            }
        }
    }

    /// Also the `highlight` value of `<scheme>://permissions?highlight=<id>`.
    var id: String
    var kind: PermissionKind
    var section: Section
    /// The row's name for kinds that have no System Settings pane (keychain items, switches,
    /// helpers), or to replace the pane's name.
    var title: LocalizedStringResource?
    var use: LocalizedStringResource
    var without: LocalizedStringResource?
    var note: LocalizedStringResource?
    /// Bundle IDs of the apps that Automation controls, shown as chips with their own state.
    var automationTargets: [String] = []
    /// A Bonjour type from the app's `NSBonjourServices`, browsed to read the Local Network state.
    var bonjourType: String?
    /// Folders in the home folder that Files & Folders covers here ("Desktop", "Downloads").
    var folders: [String] = []
    /// The lowest macOS that has this row (Local Network starts at 15).
    var minimumOS: OperatingSystemVersion?
    /// For kinds without a "never asked" state: true when the app asked already, so that a refusal
    /// reads as Not allowed instead of Not asked.
    var wasAsked: (@MainActor () -> Bool)?
    /// Replaces the built-in check (System Audio Recording, a keychain item the app can read).
    var check: (@MainActor () async -> PermissionState)?
    /// Replaces the built-in request.
    var request: (@MainActor () async -> Void)?
    /// For switches: the state and the setter (`launchAtLogin` defaults to `SMAppService.mainApp`).
    var isOn: (@MainActor () -> Bool)?
    var setOn: (@MainActor (Bool) -> Void)?
    /// The pill text while on, for a switch ("On" by default).
    var onLabel: LocalizedStringResource?

    var isRequired: Bool {
        section == .required
    }
}

// MARK: - PermissionsKit

@MainActor
enum PermissionsKit {
    /// A new manager reads Not determined until locationd answers it, so one manager made when the
    /// window opens is read for every check.
    static let locationReader = CLLocationManager()

    static var osVersion: OperatingSystemVersion {
        ProcessInfo.processInfo.operatingSystemVersion
    }

    /// "27.2", or "27" for a .0 release.
    static var versionLabel: String {
        let v = osVersion
        return v.minorVersion == 0 ? "\(v.majorVersion)" : "\(v.majorVersion).\(v.minorVersion)"
    }

    /// Membership in the admin group (gid 80).
    static var isAdministrator: Bool {
        var count: Int32 = 64
        var groups = [Int32](repeating: 0, count: Int(count))
        guard getgrouplist(NSUserName(), Int32(bitPattern: getgid()), &groups, &count) != -1 || count > 0 else {
            return false
        }
        return groups.prefix(Int(count)).contains(80)
    }

    static func atLeast(_ major: Int, _ minor: Int = 0) -> Bool {
        let v = osVersion
        return v.majorVersion > major || (v.majorVersion == major && v.minorVersion >= minor)
    }

    /// The name that System Settings shows for the pane of `kind` on the running macOS, and the
    /// first name it had when that differs. One table for every app: a rename in a new macOS is one
    /// change here. Which version introduced each newer name wasn't checked; the table switches at
    /// 15 and 27, where the names were first seen.
    static func paneName(_ kind: PermissionKind) -> (name: String, formerly: String?)? {
        switch kind {
        case .accessibility:
            if atLeast(27, 3) {
                return (String(localized: "System & App Protection Override"), String(localized: "Accessibility"))
            }
            if atLeast(27) {
                return (String(localized: "Device Control and Data Access"), String(localized: "Accessibility"))
            }
            return (String(localized: "Accessibility"), nil)
        case .screenRecording:
            return atLeast(15)
                ? (String(localized: "Screen & System Audio Recording"), String(localized: "Screen Recording"))
                : (String(localized: "Screen Recording"), nil)
        case .systemAudioRecording: return (String(localized: "System Audio Recording"), nil)
        case .microphone: return (String(localized: "Microphone"), nil)
        case .automation: return (String(localized: "Automation"), nil)
        case .fullDiskAccess: return (String(localized: "Full Disk Access"), nil)
        // "Files and Folders" became "Files & Folders": the same name, so no "formerly".
        case .filesAndFolders: return (atLeast(27) ? String(localized: "Files & Folders") : String(localized: "Files and Folders"), nil)
        case .localNetwork: return atLeast(15) ? (String(localized: "Local Network"), nil) : nil
        case .locationServices: return (String(localized: "Location Services"), nil)
        case .bluetooth: return (String(localized: "Bluetooth"), nil)
        case .calendars: return (String(localized: "Calendars"), nil)
        case .photos: return (String(localized: "Photos"), nil)
        case .notifications: return (String(localized: "Notifications"), nil)
        case .appManagement: return (String(localized: "App Management"), nil)
        case .administratorPassword: return (String(localized: "Administrator password"), nil)
        case .administratorAccount: return (String(localized: "Administrator account"), nil)
        case .keychainItem: return (String(localized: "Keychain item"), nil)
        case .launchAtLogin: return (String(localized: "Launch at login"), nil)
        case .keepDebugLogs: return (String(localized: "Keep debug logs"), nil)
        case .backgroundTask, .helper: return nil
        }
    }

    /// True for `<scheme>://permissions`, also with one slash, like the feedback links.
    static func isPermissionsURL(_ url: URL) -> Bool {
        let parts = ([url.host ?? ""] + url.pathComponents).filter { !$0.isEmpty && $0 != "/" }
        return parts.first?.lowercased() == "permissions"
    }

    /// The row id in `?highlight=<id>`.
    static func highlight(in url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "highlight" }?.value
    }

    /// Records that the app asked macOS for `kind`, for the kinds whose API can't say so.
    static func markAsked(_ kind: PermissionKind) {
        UserDefaults.standard.set(true, forKey: askedKey(kind))
    }

    static func wasAsked(_ row: PermissionRow) -> Bool {
        UserDefaults.standard.bool(forKey: askedKey(row.kind)) || (row.wasAsked?() ?? false)
    }

    // MARK: checks

    static func check(_ row: PermissionRow, app: FeedbackApp) async -> PermissionState {
        if let check = row.check {
            return await check()
        }
        switch row.kind {
        case .accessibility:
            return AXIsProcessTrusted() ? .allowed : (wasAsked(row) ? .denied : .notAsked)
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .allowed : (wasAsked(row) ? .denied : .notAsked)
        case .systemAudioRecording:
            return .unknown
        case .microphone:
            return switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: .allowed
            case .notDetermined: .notAsked
            default: .denied
            }
        case .automation:
            let states = await automationStates(row.automationTargets)
            if row.automationTargets.isEmpty {
                return .info("Asked on first use")
            }
            if states.values.contains(.denied) {
                return .denied
            }
            if states.values.contains(.allowed) {
                return .allowed
            }
            return states.values.contains(.notAsked) ? .notAsked : .unknown
        case .fullDiskAccess:
            return hasFullDiskAccess() ? .allowed : .denied
        case .filesAndFolders:
            if hasFullDiskAccess() {
                return .allowed
            }
            guard wasAsked(row), !row.folders.isEmpty else {
                return .notAsked
            }
            // Asked before, so a listing answers at once and shows no prompt.
            let home = FileManager.default.homeDirectoryForCurrentUser
            let readable = row.folders.allSatisfy { (try? FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent($0).path)) != nil }
            return readable ? .allowed : .denied
        case .localNetwork:
            guard let type = row.bonjourType else {
                return .unknown
            }
            guard wasAsked(row) else {
                return .notAsked
            }
            return await browse(type)
        case .locationServices:
            return switch locationReader.authorizationStatus {
            case .authorizedAlways, .authorizedWhenInUse: .allowed
            case .notDetermined: .notAsked
            default: .denied
            }
        case .bluetooth:
            return switch CBManager.authorization {
            case .allowedAlways: .allowed
            case .notDetermined: .notAsked
            default: .denied
            }
        case .calendars:
            let status = EKEventStore.authorizationStatus(for: .event)
            if status == .notDetermined {
                return .notAsked
            }
            if #available(macOS 14.0, *) {
                return status == .fullAccess ? .allowed : .denied
            }
            return status.rawValue == 3 ? .allowed : .denied
        case .photos:
            return switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
            case .authorized, .limited: .allowed
            case .notDetermined: .notAsked
            default: .denied
            }
        case .notifications:
            return switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .authorized, .provisional: .allowed
            case .notDetermined: .notAsked
            default: .denied
            }
        case .appManagement, .keychainItem:
            return .info("Asked on first use")
        case .administratorPassword:
            return .info("Asked each time")
        case .administratorAccount:
            return isAdministrator ? .info("Administrator", good: true) : .info("Standard account")
        case .launchAtLogin:
            return .toggle(on: row.isOn?() ?? (SMAppService.mainApp.status == .enabled))
        case .keepDebugLogs:
            return .toggle(on: row.isOn?() ?? FeedbackKeptLogs.shared(app).isOn)
        case .backgroundTask:
            return .toggle(on: row.isOn?() ?? false)
        case .helper:
            return .info("No permission")
        }
    }

    /// Full Disk Access shows no prompt, so a read of a TCC database is the whole check: it opens
    /// with the grant and is refused without it. macOS 27 keeps no database in the user's Library,
    /// so the system one comes first. On a Mac with SIP off every process can read both.
    static func hasFullDiskAccess() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/Library/Application Support/com.apple.TCC/TCC.db", home + "/Library/Application Support/com.apple.TCC/TCC.db"].contains { path in
            guard let handle = FileHandle(forReadingAtPath: path) else {
                return false
            }
            try? handle.close()
            return true
        }
    }

    /// The Automation state for each target that is installed, read off the main thread because
    /// the call can wait on the target. A target that isn't running answers nothing definite.
    static func automationStates(_ targets: [String]) async -> [String: PermissionState] {
        await withTaskGroup(of: (String, PermissionState).self) { group in
            for bundleID in targets {
                group.addTask {
                    await (bundleID, Self.boundedAutomationState(bundleID))
                }
            }
            var states: [String: PermissionState] = [:]
            for await (id, state) in group {
                states[id] = state
            }
            return states
        }
    }

    /// An app that stopped answering Apple Events never answers the permission read either: the
    /// call waits until the app quits (seen with Chrome Canary). The read runs on a thread of its
    /// own and counts as unknown after 2 seconds, and a target whose read is still waiting isn't
    /// read again, so a stuck app holds one thread instead of one per refresh.
    nonisolated static func boundedAutomationState(_ bundleID: String) async -> PermissionState {
        guard PermissionsAutomationReads.shared.begin(bundleID) else {
            return .unknown
        }
        return await withCheckedContinuation { continuation in
            let lock = NSLock()
            var resumed = false
            let finish: (PermissionState) -> Void = { state in
                lock.lock()
                defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: state)
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let state = automationState(bundleID, ask: false)
                PermissionsAutomationReads.shared.end(bundleID)
                finish(state)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { finish(.unknown) }
        }
    }

    nonisolated static func automationState(_ bundleID: String, ask: Bool) -> PermissionState {
        var target = AEAddressDesc()
        let status: OSStatus = bundleID.withCString { ptr in
            AECreateDesc(typeApplicationBundleID, ptr, strlen(ptr), &target)
            defer { AEDisposeDesc(&target) }
            return AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, ask)
        }
        // noErr, errAEEventNotPermitted, errAEEventWouldRequireUserConsent; -600 (procNotFound)
        // means the target isn't running, which says nothing about the permission.
        return switch status {
        case 0: .allowed
        case -1743: .denied
        case -1744: .notAsked
        default: .unknown
        }
    }

    /// Browses a Bonjour type for a moment: macOS refuses the browse with a policy error while
    /// Local Network is off, and lets it run while it is on.
    static func browse(_ type: String) async -> PermissionState {
        await withCheckedContinuation { continuation in
            let browser = NWBrowser(for: .bonjour(type: type, domain: nil), using: .tcp)
            let queue = DispatchQueue(label: "PermissionsKit.localNetwork")
            var finished = false
            let finish: (PermissionState) -> Void = { state in
                queue.async {
                    guard !finished else { return }
                    finished = true
                    browser.cancel()
                    continuation.resume(returning: state)
                }
            }
            browser.stateUpdateHandler = { state in
                switch state {
                case let .waiting(error), let .failed(error):
                    // kDNSServiceErr_PolicyDenied
                    if case let .dns(code) = error, code == -65570 {
                        finish(.denied)
                    }
                case .ready:
                    queue.asyncAfter(deadline: .now() + 0.5) { finish(.allowed) }
                default:
                    break
                }
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) { finish(.unknown) }
        }
    }

    static func request(_ row: PermissionRow, app: FeedbackApp) async {
        if let request = row.request {
            await request()
            markAsked(row.kind)
            if row.kind == .accessibility, atLeast(27, 3) {
                openSettings(for: row)
            }
            return
        }
        switch row.kind {
        case .accessibility:
            markAsked(.accessibility)
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
            // macOS 27.3 shows no prompt: the app is only added to Recently Requested, under the +
            // of the pane, so the pane is the next step.
            if atLeast(27, 3) {
                openSettings(for: row)
            }
        case .screenRecording:
            markAsked(.screenRecording)
            if !CGRequestScreenCaptureAccess() {
                openSettings(for: row)
            }
        case .microphone:
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .automation:
            for bundleID in row.automationTargets {
                _ = await Task.detached { Self.automationState(bundleID, ask: true) }.value
            }
        case .filesAndFolders:
            markAsked(.filesAndFolders)
            let home = FileManager.default.homeDirectoryForCurrentUser
            for folder in row.folders {
                _ = try? FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent(folder).path)
            }
        case .localNetwork:
            markAsked(.localNetwork)
            if let type = row.bonjourType {
                _ = await browse(type)
            }
        case .locationServices:
            let manager = CLLocationManager()
            locationManager = manager
            manager.requestWhenInUseAuthorization()
        case .bluetooth:
            bluetoothManager = CBCentralManager(delegate: nil, queue: nil)
        case .calendars:
            if #available(macOS 14.0, *) {
                _ = try? await EKEventStore().requestFullAccessToEvents()
            } else {
                _ = try? await EKEventStore().requestAccess(to: .event)
            }
        case .photos:
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        case .notifications:
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        default:
            openSettings(for: row)
        }
    }

    static func setOn(_ on: Bool, row: PermissionRow, app: FeedbackApp) {
        if let setOn = row.setOn {
            setOn(on)
            return
        }
        switch row.kind {
        case .launchAtLogin:
            do {
                if on {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                log.error("Launch at login: \(error.localizedDescription)")
                SMAppService.openSystemSettingsLoginItems()
            }
        case .keepDebugLogs:
            FeedbackKeptLogs.shared(app).setOn(on)
        default:
            break
        }
    }

    static func openSettings(for row: PermissionRow) {
        let link = if row.kind == .notifications {
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")"
        } else if row.kind == .launchAtLogin || row.kind == .backgroundTask {
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        } else if let anchor = row.kind.privacyAnchor {
            "x-apple.systempreferences:com.apple.preference.security?\(anchor)"
        } else {
            "x-apple.systempreferences:com.apple.preference.security"
        }
        if let url = URL(string: link) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: requests

    /// Kept alive while their prompts are up.
    private static var locationManager: CLLocationManager?
    private static var bluetoothManager: CBCentralManager?

    // MARK: asked marks

    private static func askedKey(_ kind: PermissionKind) -> String {
        "permissionsAsked.\(kind.rawValue)"
    }

}

// MARK: - PermissionsAutomationReads

/// The Automation targets whose permission read hasn't returned yet.
final class PermissionsAutomationReads: @unchecked Sendable {
    static let shared = PermissionsAutomationReads()

    func begin(_ bundleID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return waiting.insert(bundleID).inserted
    }

    func end(_ bundleID: String) {
        lock.lock()
        defer { lock.unlock() }
        waiting.remove(bundleID)
    }

    private let lock = NSLock()
    private var waiting: Set<String> = []
}

// MARK: - PermissionsModel

@MainActor
final class PermissionsModel: ObservableObject {
    init(app: FeedbackApp) {
        self.app = app
        rows = app.permissions.filter { row in
            if let minimum = row.minimumOS, !ProcessInfo.processInfo.isOperatingSystemAtLeast(minimum) {
                return false
            }
            return PermissionsKit.paneName(row.kind) != nil || row.title != nil
        }
    }

    let app: FeedbackApp
    let rows: [PermissionRow]

    @Published var states: [String: PermissionState] = [:]
    @Published var targetStates: [String: [String: PermissionState]] = [:]
    @Published var highlighted: String?
    @Published var busy: Set<String> = []

    func refresh() {
        Task {
            for row in rows {
                states[row.id] = await PermissionsKit.check(row, app: app)
                if row.kind == .automation, !row.automationTargets.isEmpty {
                    targetStates[row.id] = await PermissionsKit.automationStates(row.automationTargets)
                }
            }
        }
    }

    func act(_ row: PermissionRow) {
        let state = states[row.id] ?? .unknown
        switch state {
        case let .toggle(on):
            PermissionsKit.setOn(!on, row: row, app: app)
            refreshSoon()
        case .notAsked:
            busy.insert(row.id)
            Task {
                await PermissionsKit.request(row, app: app)
                busy.remove(row.id)
                refresh()
                refreshSoon()
            }
        default:
            PermissionsKit.openSettings(for: row)
        }
    }

    /// Prompts and password dialogs answer later than the call returns.
    func refreshSoon() {
        for delay in [0.5, 2.0, 5.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.refresh() }
        }
    }
}

// MARK: - PermissionsView

struct PermissionsView: View {
    @ObservedObject var model: PermissionsModel

    var sections: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(PermissionRow.Section.allCases, id: \.self) { section in
                let rows = model.rows.filter { $0.section == section }
                if !rows.isEmpty {
                    PermissionsSectionView(section: section, rows: rows, model: model)
                }
            }
        }
        .padding(.bottom, 14)
    }

    /// The header stays above the rows, which scroll under it and never under the title bar.
    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(scrolled ? 1 : 0)
            scroller
        }
        .frame(width: 600)
        .frame(minHeight: 300)
    }

    var scroller: some View {
        ScrollViewReader { proxy in
            ScrollView {
                sections
                    .background(GeometryReader { geo in
                        Color.clear.preference(key: PermissionsScrollOffset.self, value: geo.frame(in: .named("permissions")).minY)
                    })
            }
            .coordinateSpace(name: "permissions")
            .onPreferenceChange(PermissionsScrollOffset.self) { scrolled = $0 < -2 }
            .onChange(of: model.highlighted) { id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
            .onAppear {
                guard let id = model.highlighted else { return }
                // The rows grow when their states arrive, so scroll again after that.
                for delay in [0.2, 0.8] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 44, height: 44)
            Text(verbatim: model.app.name)
                .font(.system(size: 17, weight: .semibold))
            Spacer()
            PermissionPill(text: "macOS \(PermissionsKit.versionLabel)", style: .plain)
        }
        .padding(.horizontal, 18)
        .padding(.top, 38)
        .padding(.bottom, 12)
    }

    @State private var scrolled = false

}

private struct PermissionsScrollOffset: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct PermissionsSectionView: View {
    let section: PermissionRow.Section
    let rows: [PermissionRow]

    @ObservedObject var model: PermissionsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Image(systemName: section.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PermissionRowView.muted(section.tint, 0.75))
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(Color(nsColor: section.tint).opacity(0.12)))
                Text(section.title)
                    .font(.system(size: 15, weight: .semibold))
            }
            .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        Divider().padding(.leading, 50)
                    }
                    PermissionRowView(row: row, model: model)
                        .id(row.id)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5))
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }
}

struct PermissionRowView: View {
    static let withoutColor = muted(.systemRed, 0.62)

    let row: PermissionRow

    @ObservedObject var model: PermissionsModel

    var state: PermissionState {
        model.states[row.id] ?? .unknown
    }

    var name: String {
        if let title = row.title {
            return String(localized: title)
        }
        return PermissionsKit.paneName(row.kind)?.name ?? ""
    }

    var formerly: String? {
        row.title == nil ? PermissionsKit.paneName(row.kind)?.formerly : nil
    }

    var tile: Color {
        Color(nsColor: row.kind.tint)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: row.kind.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Self.muted(row.kind.tint, 0.55))
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tile.opacity(0.11)))
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: name)
                        .font(.system(size: 13.5, weight: .semibold))
                    if let formerly {
                        Text("formerly \(formerly)")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(row.use)
                    .foregroundStyle(.primary.opacity(0.86))
                if let without = row.without {
                    (Text("Without it:").fontWeight(.semibold) + Text(verbatim: " ") + Text(without))
                        .foregroundStyle(Self.withoutColor)
                }
                if let note = row.note {
                    Text(note)
                        .italic()
                        .foregroundStyle(.secondary)
                }
                if row.kind == .automation, !row.automationTargets.isEmpty {
                    targetChips
                }
            }
            .font(.system(size: 13))
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                pill
                button
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(model.highlighted == row.id ? Color.accentColor.opacity(0.12) : .clear)
    }

    @ViewBuilder var pill: some View {
        switch state {
        case .allowed: PermissionPill(text: String(localized: "Allowed"), style: .good)
        case .denied: PermissionPill(text: String(localized: "Not allowed"), style: row.isRequired ? .bad : .plain)
        case .notAsked: PermissionPill(text: String(localized: "Not asked"), style: .outline)
        case let .info(text, good): PermissionPill(text: String(localized: text), style: good ? .good : .plain)
        case let .toggle(on): PermissionPill(text: on ? String(localized: row.onLabel ?? "On") : String(localized: "Off"), style: on ? .good : .plain)
        case .unknown: EmptyView()
        }
    }

    @ViewBuilder var button: some View {
        let busy = model.busy.contains(row.id)
        switch state {
        case let .toggle(on):
            SwiftUI.Button(on ? String(localized: "Turn Off") : String(localized: "Turn On")) { model.act(row) }
                .controlSize(.small)
        case .notAsked:
            // macOS 27.3 shows no prompt for Accessibility: the button asks and opens the pane.
            let opensSettings = row.kind == .accessibility && PermissionsKit.atLeast(27, 3)
            actionButton(opensSettings ? "Open System Settings" : "Request Access", prominent: row.isRequired)
                .disabled(busy)
        case .denied:
            actionButton("Open System Settings", prominent: row.isRequired)
        default:
            EmptyView()
        }
    }

    var targetChips: some View {
        FeedbackFlowLayout(spacing: 4) {
            ForEach(row.automationTargets, id: \.self) { bundleID in
                let state = model.targetStates[row.id]?[bundleID] ?? .unknown
                Text(verbatim: Self.appName(bundleID))
                    .font(.system(size: 11.5))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .foregroundStyle(state == .allowed ? Color.green : Color.primary)
                    .background(RoundedRectangle(cornerRadius: 5).fill(state == .allowed ? Color.green.opacity(0.16) : Color.secondary.opacity(0.14)))
            }
        }
        .padding(.top, 3)
    }

    @ViewBuilder func actionButton(_ title: LocalizedStringResource, prominent: Bool) -> some View {
        if prominent {
            SwiftUI.Button(String(localized: title)) { model.act(row) }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        } else {
            SwiftUI.Button(String(localized: title)) { model.act(row) }
                .controlSize(.small)
        }
    }

    /// `color` mixed with the secondary text colour of each appearance: `share` of `color`.
    static func muted(_ color: NSColor, _ share: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            var resolved = color
            appearance.performAsCurrentDrawingAppearance {
                let base = color.usingColorSpace(.sRGB) ?? color
                let secondary = NSColor.secondaryLabelColor.usingColorSpace(.sRGB) ?? .gray
                resolved = base.blended(withFraction: 1 - share, of: secondary) ?? base
            }
            return resolved
        })
    }

    static func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return bundleID
        }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}

struct PermissionPill: View {
    enum Style { case good, bad, plain, outline }

    let text: String
    let style: Style

    var foreground: Color {
        switch style {
        case .good: .green
        case .bad: .red
        case .plain, .outline: .secondary
        }
    }

    var fill: Color {
        switch style {
        case .good: Color.green.opacity(0.15)
        case .bad: Color.red.opacity(0.14)
        case .plain: Color.secondary.opacity(0.15)
        case .outline: .clear
        }
    }

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 11.5, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .foregroundStyle(foreground)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(style == .outline ? Color(nsColor: .separatorColor) : .clear, lineWidth: 1))
    }

}

// MARK: - PermissionsWindow

/// The window for `PermissionsView`. One per app, checked again each time the app comes to the
/// front while it is open.
@MainActor
final class PermissionsWindow: NSObject, NSWindowDelegate {
    init(app: FeedbackApp) {
        self.app = app
    }

    static var shared: [String: PermissionsWindow] = [:]

    let app: FeedbackApp

    static func show(_ app: FeedbackApp, highlight: String? = nil) {
        let window = shared[app.name] ?? PermissionsWindow(app: app)
        shared[app.name] = window
        window.show(highlight: highlight)
    }

    /// Opens the window for `<scheme>://permissions`. False for any other link.
    static func handle(_ url: URL, app: FeedbackApp) -> Bool {
        guard PermissionsKit.isPermissionsURL(url) else { return false }
        show(app, highlight: PermissionsKit.highlight(in: url))
        return true
    }

    func show(highlight: String? = nil) {
        defer {
            // Links and debug triggers can come lowercased.
            model?.highlighted = highlight.flatMap { id in app.permissions.first { $0.id.lowercased() == id.lowercased() }?.id }
            model?.refresh()
            model?.refreshSoon()
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        }
        guard window == nil else { return }

        _ = PermissionsKit.locationReader
        let model = PermissionsModel(app: app)
        self.model = model
        let hosting = NSHostingView(rootView: PermissionsView(model: model).ignoresSafeArea())
        if #available(macOS 13.3, *) {
            hosting.safeAreaRegions = []
        }
        // As the window's content view, the hosting view grew the window to the full height of
        // the rows, past the bottom of the screen, and AppKit threw for an endless Update
        // Constraints loop as the window opened. That is a crash in an app that sets
        // NSApplicationCrashOnExceptions, as Lunar does when Sentry is on.
        hosting.sizingOptions = []
        // The scroll view has no height of its own, so the window is sized from its content.
        let view = PermissionsView(model: model)
        let measure = NSHostingView(rootView: VStack(spacing: 0) { view.header; view.sections }.frame(width: 600))
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 800
        let size = NSSize(width: 600, height: min(measure.fittingSize.height + 20, screenHeight * 0.85))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "Permissions")
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        window.contentView = container
        window.delegate = self
        window.center()
        self.window = window
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model?.refresh() }
        }
    }

    func windowWillClose(_: Notification) {
        window = nil
        model = nil
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
    }

    private var window: NSWindow?
    private var model: PermissionsModel?
    private var observer: NSObjectProtocol?
}
