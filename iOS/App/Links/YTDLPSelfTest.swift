import Foundation
import UIKit

extension LiveServices {
    /// yt-dlp inside the app, which reads and downloads links while no Mac answers.
    static func links() -> PhoneLinkService? {
        YTDLPSelfTest.startIfAsked()
        return PhoneLinks.shared
    }
}

/// `--ytdlp-selftest --ytdlp-link=<url>` (the flag can repeat): starts Python and yt-dlp, reads each link, downloads
/// the song of each song link into a temporary folder (never into the library), and writes its times and sizes to
/// Library/Caches/ytdlp-selftest.log, ending with `DONE ytdlp`. `--ytdlp-jsc=none` reads YouTube without solving its
/// challenges, `--ytdlp-update` checks for a newer yt-dlp and starts it, and `--ytdlp-update=old` downloads the newest
/// release and starts it even when the app has the same version.
@MainActor
enum YTDLPSelfTest {
    static func startIfAsked() {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--ytdlp-selftest") else { return }
        let links = args.filter { $0.hasPrefix("--ytdlp-link=") }.compactMap { URL(string: String($0.dropFirst(13))) }
        try? FileManager.default.removeItem(at: logURL)
        Task { @MainActor in
            // A launch from the command line with the screen locked runs in the background, where iOS suspends the
            // app unless it asks for time.
            let background = UIApplication.shared.beginBackgroundTask(withName: "yt-dlp self-test") {}
            defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
            // The app finishes launching first, as it would before anyone pastes a link.
            try? await Task.sleep(for: .seconds(1))
            log("STEP ytdlp solver \(YTDLP.solver)")
            // `--ytdlp-update=old` checks as if the copy in use were old, so the newest release is downloaded,
            // checked and started even when the app already has it.
            let update = args.first { $0.hasPrefix("--ytdlp-update") }
            await run(links, update: update.map { $0.hasSuffix("=old") ? "2000.01.01" : "" })
            log("DONE ytdlp")
        }
    }

    static var logURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "ytdlp-selftest.log")
    }

    static func log(_ line: String) {
        let text = String(format: "%.3f ", Date().timeIntervalSince1970) + line + "\n"
        print(text, terminator: "")
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: logURL)
        }
    }

    private static func seconds(_ value: Double) -> String { String(format: "%.2f s", value) }

    private static func run(_ links: [URL], update: String?) async {
        let started = Date()
        do {
            let pythonSeconds = try await PythonRuntime.start()
            log("OK python started in \(seconds(pythonSeconds))")
            let ytdlp = try await YTDLP.shared.start()
            log("OK yt-dlp \(ytdlp.version) (\(ytdlp.source), ejs \(ytdlp.ejs ?? "-"), Python \(ytdlp.python)) imported in \(seconds(ytdlp.importSeconds)), ready \(seconds(Date().timeIntervalSince(started))) after the start")
        } catch {
            return log("FAIL start: \(error.localizedDescription)")
        }
        if let update {
            do {
                let checked = Date()
                let changed = try await YTDLP.shared.update(force: true, current: update.isEmpty ? nil : update)
                let now = await YTDLP.shared.version()
                let file = YTDLPUpdate.installed().map { " from \($0.file.lastPathComponent)" } ?? ""
                // A forced update downloads and starts the newest release, so keeping the bundled copy is a failure.
                let ok = changed || update.isEmpty
                log("\(ok ? "OK" : "FAIL") update in \(seconds(Date().timeIntervalSince(checked))): \(changed ? "now" : "still") yt-dlp \(now?.version ?? "?") (\(now?.source ?? "?"))\(file)")
            } catch {
                log("FAIL update: \(error.localizedDescription)")
            }
        }
        for link in links {
            await check(link)
        }
    }

    private static func check(_ link: URL) async {
        log("LINK \(link.absoluteString)")
        let details: MacWire.LinkDetails
        do {
            let read = try await YTDLP.shared.details(of: link)
            details = read.details
            log("OK read a \(details.kind.rawValue) of \(details.site) in \(seconds(read.answer.seconds ?? 0)): \(details.title) | \(details.artist ?? "-") | \(details.entries?.count ?? 1) songs | \(details.duration.map { String(format: "%.0f s", $0) } ?? "-")")
            for solve in read.answer.solves ?? [] {
                log("OK challenge solved by \(solve.provider) in \(seconds(solve.seconds))\(solve.preprocessed ? " from the kept player" : " parsing the player") (\(solve.bytes / 1024) KB script)")
            }
            if read.answer.solves?.isEmpty != false { log("OK no challenge solved") }
        } catch {
            return log("FAIL read: \(error.localizedDescription)")
        }
        guard let song = details.song ?? details.entries?.first, let url = URL(string: song.link) else { return }
        do {
            let folder = FileManager.default.temporaryDirectory.appending(path: "ytdlp-selftest")
            let download = try await PhoneLinks.shared.timedDownload(link: url, names: nil, into: folder, addToLibrary: false) { _ in }
            let size = Double(download.bytes) / 1_048_576
            let speed = download.fetchSeconds > 0 ? size / download.fetchSeconds : 0
            log("OK downloaded \(download.format) \(download.byYTDLP ? "by yt-dlp" : "by URLSession"): \(String(format: "%.2f MB in %.2f s (%.1f MB/s)", size, download.fetchSeconds, speed)) after waiting \(seconds(download.waitSeconds)) for the site, \(seconds(download.totalSeconds)) with reading and writing")
            let expected = download.expectedDuration ?? 0
            let matches = expected > 0 && abs(download.duration - expected) <= 2
            log("\(matches ? "OK" : "FAIL") length \(String(format: "%.1f s", download.duration)), page says \(String(format: "%.1f s", expected)) -> \(download.file.lastPathComponent)")
            try? FileManager.default.removeItem(at: folder)
        } catch {
            log("FAIL download: \(error.localizedDescription)")
        }
    }
}
