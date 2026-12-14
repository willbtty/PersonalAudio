import Foundation

/// Launch arguments used by the UI tests.
enum LaunchOptions {
    /// `-uiTesting`: start from a clean slate (no saved server, tokens, caches or downloads).
    static let isUITesting = ProcessInfo.processInfo.arguments.contains("-uiTesting")

    static func resetIfNeeded() {
        guard isUITesting else { return }
        KeychainTokenStorage().save(nil)
        if let bundleId = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleId)
        }
        try? FileManager.default.removeItem(at: DiskCache.directory)
        try? FileManager.default.removeItem(at: DownloadPaths.root)
    }
}
