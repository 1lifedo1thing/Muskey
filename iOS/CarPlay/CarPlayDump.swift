import CarPlay
import MediaPlayer
import os

/// Writes the CarPlay screens as text, for tests and for checking the `--mock` app without a car screen.
@MainActor
enum CarPlayDump {
    static let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "CarPlay")

    static func log(_ templates: [CPTemplate], activity: DashboardActivity) {
        var text = templates.enumerated().map { "[\($0.offset + 1)] " + describe($0.element) }.joined(separator: "\n")
        if templates.isEmpty { text = "(CarPlay not connected)" }
        let state = activity.lastSent?.state
        text += "\nLive Activity: \(activity.activity == nil ? "none" : "running"), updates \(activity.sentCount)"
        if activity.push != nil {
            text += ", pushes \(activity.pushCount)" + (activity.pushToken == nil ? " (no token)" : "") + (activity.lastPushStatus.map { " last \($0)" } ?? "")
        }
        if let state { text += ", line “\(state.line)”, next “\(state.next)”, shift “\(state.shift)”, \(state.playing ? "playing" : "paused")" }
        for line in text.split(separator: "\n") { log.info("\(line, privacy: .public)") }
    }

    static func describe(_ template: CPTemplate) -> String {
        if let template = template as? CPNowPlayingTemplate { return describe(template) }
        guard let list = template as? CPListTemplate else { return String(describing: type(of: template)) }
        var lines = ["List “\(list.title ?? "")”"]
        if let header = list.listHeader {
            lines.append("  header: “\(header.title ?? "")” / “\(header.subtitle ?? "")” body: "
                + header.bodyVariants.map { "“\($0.string.replacingOccurrences(of: "\n", with: " ⏎ "))”" }.joined(separator: " | "))
        }
        if list.itemCount == 0, !list.emptyViewTitleVariants.isEmpty { lines.append("  empty: \(list.emptyViewTitleVariants.joined(separator: " | "))") }
        for section in list.sections {
            if let header = section.header { lines.append("  § \(header)") }
            for item in section.items {
                if let row = item as? CPListImageRowItem {
                    let tiles = row.elements.map { element -> String in
                        let title = (element as? CPListImageRowItemImageGridElement)?.title ?? ""
                        return element.isEnabled ? "[\(title)]" : "[\(title) (off)]"
                    }
                    lines.append("    " + tiles.joined(separator: " "))
                } else if let item = item as? CPListItem {
                    lines.append("    \(item.isPlaying ? "▶︎" : "·") \(item.text ?? "")\(item.detailText.map { " — \($0)" } ?? "")")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    static func describe(_ template: CPNowPlayingTemplate) -> String {
        let buttons = template.nowPlayingButtons.map { button -> String in
            let label = (button as? CPNowPlayingImageButton)?.image?.accessibilityLabel ?? "?"
            return "\(label)\(button.isSelected ? " (selected)" : "")\(button.isEnabled ? "" : " (off)")"
        }
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        let title = info[MPMediaItemPropertyTitle] as? String ?? ""
        let artist = info[MPMediaItemPropertyArtist] as? String ?? ""
        let album = info[MPMediaItemPropertyAlbumTitle] as? String ?? ""
        let rate = info[MPNowPlayingInfoPropertyPlaybackRate] as? Double ?? 0
        return """
        Now Playing “\(title)” / “\(artist)” / “\(album)” rate \(String(format: "%.2f", rate))
          buttons: \(buttons.joined(separator: ", "))
          up next: \(template.isUpNextButtonEnabled ? "“\(template.upNextTitle)”" : "off"), mini player \(template.allowsMiniPlayer ? "allowed" : "off")
        """
    }

    /// Taps the row at `row` of a list, counting the rows of every section.
    static func select(row: Int, in template: CPTemplate?) {
        guard let list = template as? CPListTemplate else { return }
        let items = list.sections.flatMap(\.items).compactMap { $0 as? CPListItem }
        guard items.indices.contains(row) else { return }
        let item = items[row]
        item.handler?(item) {}
    }
}
