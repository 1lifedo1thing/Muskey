import Foundation

// `muskey --add LINK...`: Muskey adds the album or playlist of each link to the library, one after another, as ⌘↩ does
// in Open URL. The tool prints how each one goes on standard error and the folder of each one on standard output.
// It exits with 0 when every song was added or was in the library already, 1 when a song failed, and 2 when a link
// can't be added.

func addAlbums(_ options: Options) -> Never {
    let changes = options.request
    if changes.key != nil || changes.stems != nil || changes.mute != nil || changes.speed != nil || changes.from != nil || changes.to != nil
        || changes.notes != nil || changes.capo != nil || changes.view != nil || changes.format != nil || changes.link {
        fail("--add adds albums as they are, without --key, --stems, --mute, --speed, --from, --to, --notes, --capo, --view, --format or --link", code: 2)
    }
    guard !options.inputs.isEmpty else { fail("--add needs a link to an album or a playlist", code: 2) }
    let currentFolder = FileManager.default.currentDirectoryPath
    func absolute(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        return expanded.hasPrefix("/") ? expanded : (currentFolder as NSString).appendingPathComponent(expanded)
    }
    if options.inputs.contains(where: { FileManager.default.fileExists(atPath: absolute($0)) }) {
        fail("--add takes links to albums or playlists, not files", code: 2)
    }

    var request = CLIRequest(command: .add)
    // A link given twice is added once.
    request.inputs = options.inputs.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    if let output = options.output {
        // The folder is made here, with the permissions of the shell, before Muskey writes into it.
        let path = absolute(output)
        var isFolder: ObjCBool = false
        if output == "-" || FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue {
            fail("-o takes a folder with --add", code: 2)
        }
        do { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) } catch { fail("the folder \(output) can't be created", code: 2) }
        request.folder = realPath(path)
    }

    let started = send(request)
    if let error = started.error {
        // A folder that -o made for nothing goes away again. rmdir removes only an empty folder.
        if let folder = request.folder { rmdir(folder) }
        fail(error, code: 2)
    }
    let jobs = started.jobs ?? []
    let progress = Progress()
    progress.quiet = options.quiet || options.json

    // Ctrl-C stops the albums in Muskey too: the songs that download finish, and nothing is written.
    signal(SIGINT, SIG_IGN)
    let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    interrupt.setEventHandler {
        progress.end()
        for job in jobs { _ = try? sendToMuskey(CLIRequest(command: .cancel, job: job)) }
        printError("Stopped")
        exit(130)
    }
    interrupt.resume()

    let links = request.inputs
    DispatchQueue.global().async {
        var code: Int32 = 0
        for (job, link) in zip(jobs, links) {
            var state = CLIResponse(job: job)
            while !state.done {
                do {
                    guard let next = try sendToMuskey(CLIRequest(command: .album, job: job)) else { fail("Muskey quit before the job was done") }
                    state = next
                } catch {
                    fail(error.localizedDescription)
                }
                guard !state.done else { break }
                DispatchQueue.main.sync { progress.show(state.step, nil) }
                Thread.sleep(forTimeInterval: 0.5)
            }
            DispatchQueue.main.sync {
                progress.end()
                code = max(code, report(state, link: link, options))
            }
        }
        exit(code)
    }
    withExtendedLifetime(interrupt) { dispatchMain() }
}

/// Prints how an album ended and gives its exit code.
private func report(_ state: CLIResponse, link: String, _ options: Options) -> Int32 {
    // An album whose songs were all in the library already has no folder of its own.
    let folder = state.output.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
    // With --json, every link gets a line of JSON, also one that failed before its album was read.
    if options.json {
        var status = state.album ?? AlbumStatus(id: state.job ?? "", link: link)
        status.done = true
        status.error = status.error ?? state.error
        print(json(status, folder: folder))
    }
    guard let album = state.album, album.total > 0 else {
        printError("Error: \(state.error ?? "the album couldn't be added")")
        return 2
    }
    if let error = state.error, album.failed == 0 {
        printError("Error: \(error)")
        return 1
    }
    let title = album.title ?? "The album"
    func songs(_ count: Int) -> String { count == 1 ? "1 song" : "\(count) songs" }
    if !options.quiet, !options.json {
        if album.failed > 0 {
            printError("Added \(title): \(songs(album.added)), \(album.failed) failed")
        } else if album.added == 0 {
            printError("\(title) is already in the library")
        } else {
            printError("Added \(title): \(songs(album.added))" + (album.skipped > 0 ? ", \(album.skipped) already in the library" : ""))
        }
    }
    if !options.json, let folder { print(folder) }
    guard album.failed > 0 else { return 0 }
    if options.quiet || options.json { printError("Error: \(state.error ?? "\(songs(album.failed)) couldn't be downloaded")") }
    for song in album.failedSongs ?? [] { printError("  \(song)") }
    return 1
}

/// The status as `/api/album/ID` gives it, with the album's folder as `path`.
private func json(_ album: AlbumStatus, folder: String?) -> String {
    guard let data = try? JSONEncoder().encode(album), var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return "{}" }
    if let folder { object["path"] = folder }
    let encoded = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    return String(decoding: encoded, as: UTF8.self)
}
