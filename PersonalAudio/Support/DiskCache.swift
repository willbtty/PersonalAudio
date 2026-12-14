import Foundation

/// Tiny JSON-on-disk store (Application Support) used for offline state: the last known user,
/// libraries, pending sync operations and the downloads manifest.
nonisolated enum DiskCache {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appending(path: "PersonalAudio", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func url(for key: String) -> URL {
        directory.appending(path: "\(key).json")
    }

    static func save<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url(for: key), options: [.atomic])
    }

    static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = try? Data(contentsOf: url(for: key)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func remove(key: String) {
        try? FileManager.default.removeItem(at: url(for: key))
    }
}
