import Foundation

nonisolated enum DownloadPaths {
    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var url = base.appending(path: "Downloads", directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
        return url
    }

    static func directory(for itemId: String) -> URL {
        root.appending(path: itemId, directoryHint: .isDirectory)
    }

    static func coverURL(for itemId: String) -> URL {
        directory(for: itemId).appending(path: "cover.jpg")
    }

    static func fileExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }
}

/// A fully downloaded book: the expanded item JSON plus one local file per audio track.
nonisolated struct DownloadedBook: Codable, Hashable, Sendable, Identifiable {
    var item: LibraryItem
    var fileNames: [String]
    var totalBytes: Double
    var downloadedAt: Date

    var id: String { item.id }
    var directory: URL { DownloadPaths.directory(for: item.id) }
    var tracks: [AudioTrack] { (item.media.tracks ?? []).sorted { $0.startOffset < $1.startOffset } }

    var filesExist: Bool {
        fileNames.allSatisfy { DownloadPaths.fileExists(directory.appending(path: $0)) }
    }
}

/// An in-progress download (persisted so it survives app relaunches).
nonisolated struct ActiveDownload: Codable, Hashable, Sendable {
    var item: LibraryItem
    var fileNames: [String]
    var expectedBytes: [Double]
    var receivedBytes: [Double]
    var completed: Set<Int>
    var retries: [Int: Int]
    var errorMessage: String?

    var tracks: [AudioTrack] { (item.media.tracks ?? []).sorted { $0.startOffset < $1.startOffset } }

    var progress: Double {
        guard !fileNames.isEmpty else { return 0 }
        let expected = expectedBytes.reduce(0, +)
        if expected > 0 {
            var received = 0.0
            for index in fileNames.indices {
                received += completed.contains(index) ? expectedBytes[index] : min(receivedBytes[index], expectedBytes[index])
            }
            return min(1, received / expected)
        }
        return Double(completed.count) / Double(fileNames.count)
    }
}

/// Identifies a background download task across app launches (stored in `taskDescription`).
nonisolated struct DownloadTaskInfo: Sendable, Equatable {
    var itemId: String
    var trackIndex: Int
    var fileName: String

    var encoded: String { "\(itemId)|\(trackIndex)|\(fileName)" }

    init(itemId: String, trackIndex: Int, fileName: String) {
        self.itemId = itemId
        self.trackIndex = trackIndex
        self.fileName = fileName
    }

    init?(encoded: String?) {
        guard let parts = encoded?.split(separator: "|", omittingEmptySubsequences: false), parts.count == 3,
              let index = Int(parts[1]) else { return nil }
        itemId = String(parts[0])
        trackIndex = index
        fileName = String(parts[2])
    }
}
