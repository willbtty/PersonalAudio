import Foundation
import Observation

/// Work that has to reach the server eventually: listening sessions recorded offline, progress
/// that failed to sync, and bookmark edits made without a connection. Persisted to disk and
/// flushed whenever the connection manager finds the server again.
@Observable
final class PendingSyncQueue {
    nonisolated enum Operation: Codable, Hashable, Sendable {
        case localSession(LocalPlaybackSession)
        case progress(itemId: String, currentTime: Double, duration: Double, isFinished: Bool)
        case createBookmark(itemId: String, time: Double, title: String)
        case updateBookmark(itemId: String, time: Double, title: String)
        case deleteBookmark(itemId: String, time: Double)
    }

    private(set) var operations: [Operation]
    private(set) var isFlushing = false

    @ObservationIgnored private let storageKey: String?

    init(storageKey: String? = "pendingSync") {
        self.storageKey = storageKey
        if let storageKey {
            operations = DiskCache.load([Operation].self, key: storageKey) ?? []
        } else {
            operations = []
        }
    }

    var isEmpty: Bool { operations.isEmpty }

    func enqueue(_ operation: Operation) {
        // Coalesce so the queue never grows without bound while offline.
        switch operation {
        case .localSession(let session):
            operations.removeAll {
                if case .localSession(let existing) = $0 { return existing.id == session.id }
                return false
            }
        case .progress(let itemId, _, _, _):
            operations.removeAll {
                if case .progress(let existingId, _, _, _) = $0 { return existingId == itemId }
                return false
            }
        case .deleteBookmark(let itemId, let time):
            // Creating then deleting offline cancels out.
            let hadPendingCreate = operations.contains {
                if case .createBookmark(itemId, time, _) = $0 { return true }
                return false
            }
            operations.removeAll {
                switch $0 {
                case .createBookmark(itemId, time, _), .updateBookmark(itemId, time, _): return true
                default: return false
                }
            }
            if hadPendingCreate {
                persist()
                return
            }
        case .updateBookmark(let itemId, let time, let title):
            // Renaming a bookmark that was created offline just changes the pending create.
            if let index = operations.firstIndex(where: {
                if case .createBookmark(itemId, time, _) = $0 { return true }
                return false
            }) {
                operations[index] = .createBookmark(itemId: itemId, time: time, title: title)
                persist()
                return
            }
            operations.removeAll {
                if case .updateBookmark(itemId, time, _) = $0 { return true }
                return false
            }
        case .createBookmark:
            break
        }
        operations.append(operation)
        persist()
    }

    /// Sends everything in order. Stops at the first connectivity or auth failure and tries again
    /// on the next flush.
    func flush(using client: ABSClient) async {
        guard !isFlushing, !operations.isEmpty, client.isAuthenticated else { return }
        isFlushing = true
        defer { isFlushing = false }

        while let operation = operations.first {
            do {
                try await send(operation, using: client)
                removeFirst(matching: operation)
            } catch ABSError.http(let status, _) where status != 401 && status != 429 {
                // The server answered but rejected it (item deleted, bookmark exists...):
                // retrying won't help, so drop it rather than block everything behind it.
                removeFirst(matching: operation)
            } catch ABSError.decoding {
                removeFirst(matching: operation)
            } catch {
                return
            }
        }
    }

    private func removeFirst(matching operation: Operation) {
        if let index = operations.firstIndex(of: operation) {
            operations.remove(at: index)
            persist()
        }
    }

    private func send(_ operation: Operation, using client: ABSClient) async throws {
        switch operation {
        case .localSession(let session):
            _ = try await client.send(API.syncLocalSession(session))
        case .progress(let itemId, let currentTime, let duration, let isFinished):
            let progress = duration > 0 ? min(1, currentTime / duration) : 0
            let payload = ProgressUpdatePayload(currentTime: currentTime, duration: duration, progress: progress, isFinished: isFinished)
            _ = try await client.send(API.updateProgress(itemId: itemId, payload: payload))
        case .createBookmark(let itemId, let time, let title):
            _ = try await client.send(API.createBookmark(itemId: itemId, time: time, title: title))
        case .updateBookmark(let itemId, let time, let title):
            _ = try await client.send(API.updateBookmark(itemId: itemId, time: time, title: title))
        case .deleteBookmark(let itemId, let time):
            _ = try await client.send(API.deleteBookmark(itemId: itemId, time: time))
        }
    }

    func removeAll() {
        operations = []
        persist()
    }

    /// A newer live sync succeeded, so any queued progress for the item is stale.
    func removeProgress(for itemId: String) {
        let before = operations.count
        operations.removeAll {
            if case .progress(itemId, _, _, _) = $0 { return true }
            return false
        }
        if operations.count != before { persist() }
    }

    func removeLocalSession(id: String) {
        let before = operations.count
        operations.removeAll {
            if case .localSession(let session) = $0 { return session.id == id }
            return false
        }
        if operations.count != before { persist() }
    }

    /// Latest position recorded offline for an item that hasn't reached the server yet.
    func pendingPosition(for itemId: String) -> Double? {
        for operation in operations.reversed() {
            switch operation {
            case .progress(itemId, let currentTime, _, _):
                return currentTime
            case .localSession(let session) where session.libraryItemId == itemId:
                return session.currentTime
            default:
                continue
            }
        }
        return nil
    }

    private func persist() {
        guard let storageKey else { return }
        DiskCache.save(operations, key: storageKey)
    }
}
