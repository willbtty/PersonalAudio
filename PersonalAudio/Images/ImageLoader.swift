import Foundation
import UIKit

/// Loads cover art and author photos through the authenticated API client (so failover and
/// token refresh apply), with memory + disk caching. Falls back to downloaded covers offline.
final class ImageLoader {
    private let client: ABSClient
    private let memory = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var misses: Set<String> = []
    private let diskDirectory: URL

    /// Returns a local cover file for downloaded items.
    var localCoverProvider: ((String) -> URL?)?

    init(client: ABSClient) {
        self.client = client
        memory.countLimit = 300
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        diskDirectory = caches.appending(path: "Images", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }

    func cachedCover(itemId: String, width: Int) -> UIImage? {
        memory.object(forKey: Self.key(path: API.coverPath(itemId: itemId), width: width) as NSString)
    }

    func cover(itemId: String, width: Int) async -> UIImage? {
        if let image = await image(path: API.coverPath(itemId: itemId), width: width) {
            return image
        }
        if let local = localCoverProvider?(itemId) {
            return await Self.decode(fileURL: local, maxPixel: width)
        }
        return nil
    }

    func authorImage(authorId: String, width: Int) async -> UIImage? {
        await image(path: API.authorImagePath(authorId: authorId), width: width)
    }

    func image(path: String, width: Int) async -> UIImage? {
        let key = Self.key(path: path, width: width)
        if let cached = memory.object(forKey: key as NSString) {
            return cached
        }
        if misses.contains(key) {
            return nil
        }
        if let task = inFlight[key] {
            return await task.value
        }

        let fileURL = diskDirectory.appending(path: Self.fileName(for: key))
        let task = Task<UIImage?, Never> {
            if let image = await Self.decode(fileURL: fileURL, maxPixel: width) {
                return image
            }
            do {
                let data = try await client.data(
                    path: path,
                    query: [URLQueryItem(name: "width", value: String(width)), URLQueryItem(name: "format", value: "jpeg")]
                )
                guard let image = await Self.decode(data: data, maxPixel: width) else { return nil }
                try? data.write(to: fileURL, options: [.atomic])
                return image
            } catch ABSError.http(let status, _) where status == 404 {
                self.misses.insert(key)
                return nil
            } catch {
                return nil
            }
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image {
            memory.setObject(image, forKey: key as NSString)
        }
        return image
    }

    func clearDiskCache() {
        try? FileManager.default.removeItem(at: diskDirectory)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
        memory.removeAllObjects()
        misses.removeAll()
    }

    private static func key(path: String, width: Int) -> String {
        "\(path)@\(width)"
    }

    private static func fileName(for key: String) -> String {
        let allowed = CharacterSet.alphanumerics
        return String(key.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }) + ".img"
    }

    private static func decode(fileURL: URL, maxPixel: Int) async -> UIImage? {
        await Task.detached(priority: .utility) { () -> UIImage? in
            guard let data = try? Data(contentsOf: fileURL) else { return nil }
            return UIImage(data: data)?.preparingForDisplay()
        }.value
    }

    private static func decode(data: Data, maxPixel: Int) async -> UIImage? {
        await Task.detached(priority: .utility) { () -> UIImage? in
            UIImage(data: data)?.preparingForDisplay()
        }.value
    }
}
