import Foundation
import QuartzCore

/// Asks the screen for 120 frames a second while a page turns. On an iPhone with ProMotion, iOS stepped most turns at
/// 60 a second even with CADisableMinimumFrameDurationOnPhone, and a display link that prefers 120 lifts the screen to
/// that rate while it runs. The link runs only during a turn, because a link held all the time would keep the screen
/// at 120 Hz and cost battery. Low Power Mode still caps the screen at 60.
@MainActor final class TurnFrameRate {
    static let shared = TurnFrameRate()

    /// The `--turn-default-rate` flag leaves the rate to iOS, to compare turns with and without the link.
    private static let off = ProcessInfo.processInfo.arguments.contains("--turn-default-rate")

    private var link: CADisplayLink?
    private var until: CFTimeInterval = 0

    /// Keeps the screen at its top rate for `seconds`. A turn back before the last one settled sets a new end.
    func hold(for seconds: Double) {
        guard !Self.off else { return }
        until = CACurrentMediaTime() + seconds
        if link == nil {
            let link = CADisplayLink(target: Target(self), selector: #selector(Target.tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        link?.isPaused = false
    }

    fileprivate func tick(_ link: CADisplayLink) {
        if link.timestamp > until { link.isPaused = true }
    }
}

/// The display link holds its target strongly, so the target holds the rate weakly.
private final class Target: NSObject {
    weak var owner: TurnFrameRate?
    init(_ owner: TurnFrameRate) { self.owner = owner }
    @objc func tick(_ link: CADisplayLink) { MainActor.assumeIsolated { owner?.tick(link) } }
}
