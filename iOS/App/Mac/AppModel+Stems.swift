import Foundation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Stems")

/// Where the song's instruments are separated, when Vocals or another instrument changes for the first time. Without a
/// paired Mac, the iPhone separates them as before. With one, StemsPlanner weighs the iPhone against each Mac that
/// answers now, and the stems of a Mac replace the song's sound once they arrive. A Mac that doesn't answer is left
/// out, and when the Mac fails or stops moving, the iPhone separates the song itself.
extension AppModel {
    /// The last choice of the planner, for the self-test.
    static var lastStemsPlan: String?
    /// `--stems-on=mac` or `--stems-on=iphone` makes that device separate, whatever the planner chose, for testing.
    private static let forcedStems = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--stems-on=") }.map { String($0.dropFirst(11)) }

    func separateStems(on player: Player) {
        guard let song = player.song, !player.streaming else { return }
        guard let link = macLink, !link.macs.isEmpty else { return player.engine.separateStems() }
        stopMacStems()
        // The planning takes a moment (it waits for the song to be decoded), which shows as the start of a separation.
        player.setMacStems(0)
        macStemsTask = Task { @MainActor [weak self] in
            await self?.planStems(for: song, on: player, link: link)
        }
    }

    /// Stops a Mac that separates for the iPhone, for another song.
    func stopMacStems() {
        macStemsTask?.cancel()
        macStemsTask = nil
    }

    private func planStems(for song: Song, on player: Player, link: MacLink) async {
        // Stems that a Mac separated for an earlier play of the song.
        if let kept = Self.keptMacStems(of: song) {
            log.info("stems: from a Mac, kept on the iPhone")
            player.engine.useStems(at: kept)
            if case .failed = player.engine.stemsState {
                // Stems of another version of the song: the iPhone separates this one.
                Self.forgetMacStems(of: song)
                player.engine.separateStems()
            }
            player.setMacStems(nil)
            return
        }
        let file = player.engine.songFile
        let onDisk = await player.engine.stemsOnDisk()
        var hash = song.contentHash
        if hash == nil, let file, !onDisk { hash = await Task.detached(priority: .userInitiated) { ContentHash.of(file) }.value }
        guard player.song?.id == song.id, !player.streaming, !Task.isCancelled else { return }
        // A Mac that answered a while ago is asked again first, for two seconds at most, so the iPhone never waits long
        // for a Mac that went away before it separates the song itself.
        await link.freshen(within: StemsPlanner.freshenWait)
        guard player.song?.id == song.id, !player.streaming, !Task.isCancelled else { return }
        let bytes = file.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.map(Int64.init) ?? song.size
        let job = StemsPlanner.Job(duration: player.duration > 0 ? player.duration : song.duration, position: player.time, speed: player.speed,
                                   bytes: bytes)
        let phone = stemsPhone(hasStems: onDisk)
        let candidates = link.stemsCandidates(for: song, hash: hash)
        var plan = StemsPlanner.plan(job, phone: phone, macs: candidates.map(\.planner))
        log.info("stems: \(Self.describe(plan), privacy: .public)")
        Self.lastStemsPlan = Self.describe(plan)
        if Self.forcedStems == "iphone" { plan = StemsPlanner.Plan(device: .iPhone, estimates: plan.estimates) }
        if Self.forcedStems == "mac", let first = candidates.first { plan = StemsPlanner.Plan(device: .mac(first.mac.id), estimates: plan.estimates) }
        switch plan.device {
        case .iPhone:
            // The engine starts first, so that an earlier failure doesn't show for a moment.
            player.engine.separateStems()
            player.setMacStems(nil)
            guard let backup = plan.backup, let candidate = candidates.first(where: { $0.mac.id == backup }) else { return }
            await separateOnMac(song, file: file, candidate: candidate, estimate: plan.estimate(.mac(backup)), on: player, backup: true)
        case let .mac(id):
            guard let candidate = candidates.first(where: { $0.mac.id == id }) else { return }
            await separateOnMac(song, file: file, candidate: candidate, estimate: plan.estimate(.mac(id)), on: player, backup: false)
        }
    }

    /// How the iPhone can separate now, as the planners see it.
    func stemsPhone(hasStems: Bool) -> StemsPlanner.Phone {
        let background = UIApplication.shared.applicationState == .background
        var phone = PhoneStemsSpeed.load().phone(inBackground: background, cpuFits: SeparationLimits.cpuFits, hasStems: hasStems)
        // Without the instruments model, the iPhone can't separate until the model is downloaded, but a Mac can.
        if !hasStems, (try? StemModelFiles.compiled(.instruments, from: models?.url(of: .instruments))) == nil {
            phone.speed = 0
            phone.firstStems = .infinity
        }
        return phone
    }

    /// Has a Mac separate the song, and plays its stems once they arrive. As a backup, the iPhone separates the song
    /// too, and the Mac's stems replace the iPhone's unless the iPhone finished first.
    private func separateOnMac(_ song: Song, file: URL?, candidate: MacLink.StemsCandidate, estimate: StemsPlanner.Estimate?, on player: Player,
                               backup: Bool) async {
        guard let link = macLink else { return }
        let folder = StemsCacheFile.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let download = folder.appendingPathComponent("mac-\(UUID().uuidString).download")
        let steps = (upload: estimate?.upload ?? 0, separation: estimate?.separation ?? 1, download: estimate?.download ?? 1)
        let total = max(0.001, steps.upload + steps.separation + steps.download)
        let began = Date()
        do {
            let url = try await link.separateStems(of: song, file: file, with: candidate, to: download) { [weak self] step, value in
                guard player.song?.id == song.id else { return }
                // The iPhone finished first: the Mac's stems aren't needed anymore.
                if backup, player.engine.stemsState == .ready {
                    self?.stopMacStems()
                    player.setMacStems(nil)
                    return
                }
                let done = switch step {
                case .upload: steps.upload * value
                case .separation: steps.upload + steps.separation * value
                case .download: steps.upload + steps.separation + steps.download * value
                }
                player.setMacStems(min(0.99, done / total))
            }
            let kept = Self.keepMacStems(url, of: song)
            log.info("stems: \(candidate.mac.name, privacy: .public) separated the song in \(Date().timeIntervalSince(began), format: .fixed(precision: 1)) s, \(estimate?.firstStems ?? 0, format: .fixed(precision: 1)) s expected")
            guard player.song?.id == song.id, !player.streaming, !Task.isCancelled else { return }
            if backup, player.engine.stemsState == .ready { return player.setMacStems(nil) }
            player.engine.useStems(at: kept)
            player.setMacStems(nil)
        } catch {
            try? FileManager.default.removeItem(at: download)
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            log.error("stems: \(candidate.mac.name, privacy: .public) didn't separate the song: \(error.localizedDescription, privacy: .public)")
            if backup, player.song?.id == song.id { player.setMacStems(nil) }
            guard !backup, player.song?.id == song.id, !player.streaming else { return }
            player.engine.separateStems()
            player.setMacStems(nil)
        }
    }

    /// Keeps the stems from a Mac where the iPhone keeps the stems that it separated, named by the song's length as
    /// the Mac read it, and remembers them by the song, since the iPhone can read a few frames more or less.
    private static func keepMacStems(_ url: URL, of song: Song) -> URL {
        guard let frames = (try? StemsCacheFile(opening: url))?.frames else { return url }
        let target = StemsCacheFile.url(key: song.memoryKey, frames: frames)
        try? FileManager.default.removeItem(at: target)
        guard (try? FileManager.default.moveItem(at: url, to: target)) != nil else { return url }
        var kept = UserDefaults.standard.dictionary(forKey: keptKey) as? [String: String] ?? [:]
        kept[song.memoryKey] = target.lastPathComponent
        // Past a thousand songs, some entries are dropped at random; their files stay with the iPhone's own stems.
        if kept.count > 1000 { kept = Dictionary(uniqueKeysWithValues: kept.shuffled().prefix(800).map { ($0.key, $0.value) }) }
        UserDefaults.standard.set(kept, forKey: keptKey)
        return target
    }

    private static let keptKey = "macStemsFiles"

    /// The stems that a Mac separated for the song before, while their file is there.
    static func keptMacStems(of song: Song) -> URL? {
        guard let name = (UserDefaults.standard.dictionary(forKey: keptKey) as? [String: String])?[song.memoryKey] else { return nil }
        let url = StemsCacheFile.folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private static func forgetMacStems(of song: Song) {
        var kept = UserDefaults.standard.dictionary(forKey: keptKey) as? [String: String] ?? [:]
        kept[song.memoryKey] = nil
        UserDefaults.standard.set(kept, forKey: keptKey)
    }

    private static func describe(_ plan: StemsPlanner.Plan) -> String {
        let parts = plan.estimates.map { e in
            String(format: "%@ first stems %.1f s, %.1f s without them (upload %.1f, separation %.1f, download %.1f)", e.device.description, e.firstStems,
                   e.missing, e.upload, e.separation, e.download)
        }
        return "separating on \(plan.device)\(plan.backup.map { " with Mac \($0) as a backup" } ?? ""): " + parts.joined(separator: "; ")
    }
}
