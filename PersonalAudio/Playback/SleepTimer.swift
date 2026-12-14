import Foundation
import Observation

/// Sleep timer state. The player drives it from its periodic tick so it stays in sync with
/// actual playback (it only counts down while audio is playing).
@Observable
final class SleepTimer {
    enum Mode: Equatable {
        case off
        case countdown(remaining: TimeInterval)
        case endOfChapter
    }

    static let presets: [Int] = [5, 10, 15, 30, 45, 60, 90]
    static let fadeDuration: TimeInterval = 10

    private(set) var mode: Mode = .off

    var isActive: Bool { mode != .off }

    var remaining: TimeInterval? {
        if case .countdown(let remaining) = mode { return remaining }
        return nil
    }

    func start(minutes: Int) {
        mode = .countdown(remaining: TimeInterval(minutes * 60))
    }

    func startEndOfChapter() {
        mode = .endOfChapter
    }

    func extend(minutes: Int) {
        if case .countdown(let remaining) = mode {
            mode = .countdown(remaining: remaining + TimeInterval(minutes * 60))
        } else {
            start(minutes: minutes)
        }
    }

    func cancel() {
        mode = .off
    }

    /// Advances the countdown. Returns the volume multiplier to apply (fades out over the last
    /// ten seconds) and whether the timer just expired.
    func advance(by elapsed: TimeInterval) -> (volume: Float, expired: Bool) {
        guard case .countdown(let remaining) = mode else { return (1, false) }
        let next = remaining - elapsed
        if next <= 0 {
            mode = .off
            return (0, true)
        }
        mode = .countdown(remaining: next)
        let volume = next < Self.fadeDuration ? Float(next / Self.fadeDuration) : 1
        return (volume, false)
    }

    var label: String {
        switch mode {
        case .off: "Sleep Timer"
        case .countdown(let remaining): TimeFormat.clock(remaining)
        case .endOfChapter: "End of Chapter"
        }
    }
}
