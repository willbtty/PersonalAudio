import Foundation
import Observation

/// Downloads books for offline listening with a background URLSession, so downloads continue
/// while the app is suspended. Each audio file is fetched through the authenticated
/// `/api/items/{id}/file/{ino}/download` route on whichever server address is active.
@Observable
final class DownloadManager {
    nonisolated enum State: Equatable, Sendable {
        case notDownloaded
        case downloading(progress: Double)
        case downloaded
        case failed(String)
    }

    private(set) var books: [String: DownloadedBook] = [:]
    private(set) var active: [String: ActiveDownload] = [:]

    var sortedBooks: [DownloadedBook] {
        books.values.sorted { $0.downloadedAt > $1.downloadedAt }
    }

    var activeDownloads: [ActiveDownload] {
        active.values.sorted { $0.item.title < $1.item.title }
    }

    var totalBytes: Double {
        books.values.reduce(0) { $0 + $1.totalBytes }
    }

    @ObservationIgnored private let client: ABSClient
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let delegate = DownloadSessionDelegate()
    @ObservationIgnored private var session: URLSession!
    /// Fallback used when the background transfer service refuses a download (it reports
    /// "unknown error" for unsigned/sideloaded builds, for example). Foreground transfers keep
    /// going while the app is open or playing audio.
    @ObservationIgnored private var foregroundSession: URLSession!
    @ObservationIgnored private var preferForegroundSession = false
    @ObservationIgnored private var lastPublishedProgress: [String: Double] = [:]

    private static let sessionIdentifier = "com.personalaudio.app.downloads"
    private static let maxRetries = 2

    init(client: ABSClient, settings: AppSettings) {
        self.client = client
        self.settings = settings
        books = DiskCache.load([String: DownloadedBook].self, key: "downloads") ?? [:]
        active = DiskCache.load([String: ActiveDownload].self, key: "activeDownloads") ?? [:]
        // Drop manifest entries whose files were removed (e.g. by "Offload App").
        books = books.filter { $0.value.filesExist }

        delegate.onProgress = { @Sendable [weak self] info, written, expected in
            Task { @MainActor [weak self] in
                self?.handleProgress(info, written: written, expected: expected)
            }
        }
        delegate.onFinished = { @Sendable [weak self] info, status, error, cancelled in
            Task { @MainActor [weak self] in
                self?.handleFinished(info, status: status, error: error, cancelled: cancelled)
            }
        }
        delegate.onBackgroundEventsFinished = { @Sendable in
            Task { @MainActor in
                BackgroundDownloadEvents.completionHandler?()
                BackgroundDownloadEvents.completionHandler = nil
            }
        }

        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        foregroundSession = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
    }

    private func allTasks() async -> [URLSessionTask] {
        let background = await session.allTasks
        let foreground = await foregroundSession.allTasks
        return background + foreground
    }

    // MARK: Queries

    func state(for itemId: String) -> State {
        if books[itemId] != nil { return .downloaded }
        if let download = active[itemId] {
            if let error = download.errorMessage { return .failed(error) }
            return .downloading(progress: download.progress)
        }
        return .notDownloaded
    }

    func downloadedBook(for itemId: String) -> DownloadedBook? {
        books[itemId]
    }

    func localCoverURL(for itemId: String) -> URL? {
        let url = DownloadPaths.coverURL(for: itemId)
        return DownloadPaths.fileExists(url) ? url : nil
    }

    // MARK: Starting & stopping

    func download(_ item: LibraryItem) async {
        guard books[item.id] == nil, active[item.id] == nil || active[item.id]?.errorMessage != nil else { return }
        // Placeholder so the UI shows progress immediately.
        active[item.id] = ActiveDownload(item: item, fileNames: [], expectedBytes: [], receivedBytes: [], completed: [], retries: [:], errorMessage: nil)
        do {
            let full: LibraryItem
            if let tracks = item.media.tracks, !tracks.isEmpty {
                full = item
            } else {
                full = try await client.send(API.item(id: item.id))
            }
            let tracks = (full.media.tracks ?? []).sorted { $0.startOffset < $1.startOffset }
            guard !tracks.isEmpty else {
                active[item.id]?.errorMessage = "This book has no audio files."
                return
            }
            let fileNames = tracks.enumerated().map { index, track in
                String(format: "%03d.%@", index + 1, track.fileExtension)
            }
            try FileManager.default.createDirectory(at: DownloadPaths.directory(for: item.id), withIntermediateDirectories: true)
            if let cover = try? await client.data(
                path: API.coverPath(itemId: item.id),
                query: [URLQueryItem(name: "width", value: "800"), URLQueryItem(name: "format", value: "jpeg")]
            ) {
                try? cover.write(to: DownloadPaths.coverURL(for: item.id), options: .atomic)
            }
            let expected = tracks.map { $0.metadata?.size ?? 0 }
            active[item.id] = ActiveDownload(
                item: full,
                fileNames: fileNames,
                expectedBytes: expected,
                receivedBytes: Array(repeating: 0, count: tracks.count),
                completed: [],
                retries: [:],
                errorMessage: nil
            )
            persistActive()
            for index in tracks.indices {
                try await enqueue(itemId: item.id, trackIndex: index)
            }
        } catch {
            active[item.id]?.errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            persistActive()
        }
    }

    func retry(_ itemId: String) async {
        guard let download = active[itemId] else { return }
        active[itemId] = nil
        await self.download(download.item)
    }

    func cancel(_ itemId: String) async {
        let tasks = await allTasks()
        for task in tasks where DownloadTaskInfo(encoded: task.taskDescription)?.itemId == itemId {
            task.cancel()
        }
        active[itemId] = nil
        persistActive()
        if books[itemId] == nil {
            try? FileManager.default.removeItem(at: DownloadPaths.directory(for: itemId))
        }
    }

    func delete(_ itemId: String) async {
        await cancel(itemId)
        books[itemId] = nil
        try? FileManager.default.removeItem(at: DownloadPaths.directory(for: itemId))
        persistBooks()
    }

    func deleteAll() async {
        let tasks = await allTasks()
        tasks.forEach { $0.cancel() }
        active = [:]
        books = [:]
        try? FileManager.default.removeItem(at: DownloadPaths.root)
        persistBooks()
        persistActive()
    }

    /// After a relaunch: mark files that finished while we were gone, and re-queue the rest.
    func resumePendingDownloads() async {
        guard !active.isEmpty else { return }
        let running = Set(await allTasks().compactMap { task -> String? in
            guard task.state == .running || task.state == .suspended,
                  let info = DownloadTaskInfo(encoded: task.taskDescription) else { return nil }
            return "\(info.itemId)|\(info.trackIndex)"
        })
        for (itemId, download) in active where download.errorMessage == nil && !download.fileNames.isEmpty {
            for (index, fileName) in download.fileNames.enumerated() where !download.completed.contains(index) {
                let file = DownloadPaths.directory(for: itemId).appending(path: fileName)
                if DownloadPaths.fileExists(file) {
                    active[itemId]?.completed.insert(index)
                } else if !running.contains("\(itemId)|\(index)") {
                    try? await enqueue(itemId: itemId, trackIndex: index)
                }
            }
            finishIfComplete(itemId)
        }
        persistActive()
    }

    // MARK: Internals

    private func enqueue(itemId: String, trackIndex: Int, foreground: Bool = false) async throws {
        guard let download = active[itemId], download.tracks.indices.contains(trackIndex) else { return }
        let track = download.tracks[trackIndex]
        let path: String
        if let ino = track.ino {
            path = "api/items/\(itemId)/file/\(ino)/download"
        } else if let contentURL = track.contentUrl {
            path = contentURL
        } else {
            throw ABSError.invalidResponse
        }
        var request = try await client.authorizedRequest(path: path)
        request.allowsCellularAccess = settings.allowCellularDownloads
        let useForeground = foreground || preferForegroundSession
        let targetSession: URLSession = useForeground ? foregroundSession : session
        let task = targetSession.downloadTask(with: request)
        task.taskDescription = DownloadTaskInfo(itemId: itemId, trackIndex: trackIndex, fileName: download.fileNames[trackIndex]).encoded
        task.resume()
    }

    private func handleProgress(_ info: DownloadTaskInfo, written: Int64, expected: Int64) {
        guard var download = active[info.itemId], download.receivedBytes.indices.contains(info.trackIndex) else { return }
        download.receivedBytes[info.trackIndex] = Double(written)
        if expected > 0, download.expectedBytes[info.trackIndex] <= 0 {
            download.expectedBytes[info.trackIndex] = Double(expected)
        }
        // Throttle UI updates to ~0.5% steps.
        let progress = download.progress
        if abs(progress - (lastPublishedProgress[info.itemId] ?? -1)) >= 0.005 {
            lastPublishedProgress[info.itemId] = progress
            active[info.itemId] = download
        }
    }

    private func handleFinished(_ info: DownloadTaskInfo, status: Int?, error: String?, cancelled: Bool) {
        guard active[info.itemId] != nil else { return }
        if cancelled { return }
        if let status, (200..<300).contains(status), error == nil {
            active[info.itemId]?.completed.insert(info.trackIndex)
            finishIfComplete(info.itemId)
            persistActive()
            return
        }
        // A 2xx followed by didCompleteWithError(nil) never reaches here; any other result
        // is a failure for this file.
        let attempts = active[info.itemId]?.retries[info.trackIndex] ?? 0
        guard attempts < Self.maxRetries else {
            active[info.itemId]?.errorMessage = error ?? "Download failed (HTTP \(status ?? 0))."
            persistActive()
            return
        }
        active[info.itemId]?.retries[info.trackIndex] = attempts + 1
        // No HTTP status means the transfer itself failed; retry outside the background service.
        let retryInForeground = status == nil
        if retryInForeground {
            preferForegroundSession = true
        }
        Task {
            if status == 401 {
                try? await client.refreshTokens()
            }
            do {
                try await enqueue(itemId: info.itemId, trackIndex: info.trackIndex, foreground: retryInForeground)
            } catch {
                active[info.itemId]?.errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                persistActive()
            }
        }
    }

    private func finishIfComplete(_ itemId: String) {
        guard let download = active[itemId], !download.fileNames.isEmpty,
              download.completed.count == download.fileNames.count else { return }
        let directory = DownloadPaths.directory(for: itemId)
        let total = download.fileNames.reduce(0.0) { sum, name in
            let attributes = try? FileManager.default.attributesOfItem(atPath: directory.appending(path: name).path(percentEncoded: false))
            return sum + Double((attributes?[.size] as? NSNumber)?.int64Value ?? 0)
        }
        books[itemId] = DownloadedBook(item: download.item, fileNames: download.fileNames, totalBytes: total, downloadedAt: Date())
        active[itemId] = nil
        lastPublishedProgress[itemId] = nil
        persistBooks()
        persistActive()
    }

    private func persistBooks() {
        DiskCache.save(books, key: "downloads")
    }

    private func persistActive() {
        DiskCache.save(active, key: "activeDownloads")
    }
}
