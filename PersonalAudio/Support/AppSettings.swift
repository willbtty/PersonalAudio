import Foundation
import Observation

/// User preferences, persisted in UserDefaults.
@Observable
final class AppSettings {
    static let skipIntervals: [Double] = [5, 10, 15, 30, 45, 60, 90]
    static let playbackRates: [Float] = [0.75, 0.8, 0.9, 1.0, 1.1, 1.2, 1.25, 1.3, 1.4, 1.5, 1.75, 2.0, 2.5, 3.0]

    var skipBackwardInterval: Double {
        didSet { defaults.set(skipBackwardInterval, forKey: Keys.skipBackward) }
    }

    var skipForwardInterval: Double {
        didSet { defaults.set(skipForwardInterval, forKey: Keys.skipForward) }
    }

    var defaultPlaybackRate: Float {
        didSet { defaults.set(defaultPlaybackRate, forKey: Keys.defaultRate) }
    }

    /// Lock screen / Control Center progress shows the current chapter (true) or whole book.
    var lockScreenUsesChapterProgress: Bool {
        didSet { defaults.set(lockScreenUsesChapterProgress, forKey: Keys.lockScreenChapter) }
    }

    /// Rewind a few seconds when resuming after a pause, scaled by how long it was paused.
    var smartRewind: Bool {
        didSet { defaults.set(smartRewind, forKey: Keys.smartRewind) }
    }

    var allowCellularDownloads: Bool {
        didSet { defaults.set(allowCellularDownloads, forKey: Keys.cellularDownloads) }
    }

    var selectedLibraryId: String? {
        didSet { defaults.set(selectedLibraryId, forKey: Keys.selectedLibrary) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.skipBackward: 15.0,
            Keys.skipForward: 30.0,
            Keys.defaultRate: Float(1.0),
            Keys.lockScreenChapter: true,
            Keys.smartRewind: true,
            Keys.cellularDownloads: true,
        ])
        skipBackwardInterval = defaults.double(forKey: Keys.skipBackward)
        skipForwardInterval = defaults.double(forKey: Keys.skipForward)
        defaultPlaybackRate = defaults.float(forKey: Keys.defaultRate)
        lockScreenUsesChapterProgress = defaults.bool(forKey: Keys.lockScreenChapter)
        smartRewind = defaults.bool(forKey: Keys.smartRewind)
        allowCellularDownloads = defaults.bool(forKey: Keys.cellularDownloads)
        selectedLibraryId = defaults.string(forKey: Keys.selectedLibrary)
    }

    private enum Keys {
        static let skipBackward = "settings.skipBackward"
        static let skipForward = "settings.skipForward"
        static let defaultRate = "settings.defaultRate"
        static let lockScreenChapter = "settings.lockScreenChapter"
        static let smartRewind = "settings.smartRewind"
        static let cellularDownloads = "settings.cellularDownloads"
        static let selectedLibrary = "settings.selectedLibrary"
    }
}
