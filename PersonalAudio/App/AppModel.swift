import Foundation
import Observation

/// Root state: wires the services together and owns session-level data (user, libraries,
/// progress and bookmarks).
@Observable
final class AppModel {
    enum Phase: Equatable {
        case launching
        case signedOut
        case signedIn
    }

    private(set) var phase: Phase = .launching
    private(set) var user: ABSUser?
    private(set) var libraries: [Library] = []
    private(set) var progressByItem: [String: MediaProgress] = [:]
    private(set) var bookmarksByItem: [String: [Bookmark]] = [:]
    /// Bumped when data changes in a way that should refresh visible lists (e.g. progress).
    private(set) var contentVersion = 0
    var errorMessage: String?

    let settings: AppSettings
    let connection: ConnectionManager
    let client: ABSClient
    let images: ImageLoader
    let syncQueue: PendingSyncQueue
    let downloads: DownloadManager
    let player: PlayerController

    var selectedLibrary: Library? {
        libraries.first { $0.id == settings.selectedLibraryId } ?? libraries.first
    }

    var isOffline: Bool { connection.isOffline }

    init() {
        let settings = AppSettings()
        let connection = ConnectionManager(configuration: ServerConfigurationStore().load())
        let client = ABSClient(connection: connection)
        let images = ImageLoader(client: client)
        let syncQueue = PendingSyncQueue()
        let downloads = DownloadManager(client: client, settings: settings)
        let player = PlayerController(client: client, connection: connection, settings: settings, syncQueue: syncQueue, images: images)

        self.settings = settings
        self.connection = connection
        self.client = client
        self.images = images
        self.syncQueue = syncQueue
        self.downloads = downloads
        self.player = player

        images.localCoverProvider = { [weak downloads] itemId in downloads?.localCoverURL(for: itemId) }
        player.downloadProvider = { [weak downloads] itemId in downloads?.downloadedBook(for: itemId) }
        player.resumePositionProvider = { [weak self] itemId in self?.resumePosition(for: itemId) }
        player.onProgress = { [weak self] itemId, time, duration, finished in
            self?.recordLocalProgress(itemId: itemId, currentTime: time, duration: duration, finished: finished)
        }
        connection.onActiveAddressChange = { [weak self] address in
            guard let self else { return }
            self.player.activeAddressChanged(to: address)
            if address != nil {
                Task { await self.syncQueue.flush(using: self.client) }
            }
        }
        client.onAuthenticationLost = { [weak self] in
            self?.handleAuthenticationLost()
        }
    }

    // MARK: Lifecycle

    func start() async {
        connection.startMonitoringNetwork()
        guard client.isAuthenticated, !connection.configuration.isEmpty else {
            phase = .signedOut
            return
        }
        restoreCachedState()
        phase = .signedIn
        await connection.resolve()
        await refreshAll()
        await downloads.resumePendingDownloads()
    }

    func appBecameActive() async {
        guard phase == .signedIn else { return }
        connection.setAppActive(true)
        await connection.resolve()
        await syncQueue.flush(using: client)
        await refreshUser()
    }

    func appWentToBackground() {
        connection.setAppActive(false)
    }

    func refreshAll() async {
        await syncQueue.flush(using: client)
        await refreshUser()
        await loadLibraries()
    }

    // MARK: Sign in / out

    /// Saves the addresses, checks which one answers, then logs in through it.
    func signIn(primary: ServerAddress, backup: ServerAddress?, username: String, password: String) async throws {
        var addresses = [primary]
        if let backup { addresses.append(backup) }
        connection.configuration = ServerConfiguration(addresses: addresses)
        guard await connection.checkAllAddresses() != nil else {
            throw ABSError.offline
        }
        let response = try await client.login(username: username, password: password)
        apply(user: response.user)
        if settings.selectedLibraryId == nil {
            settings.selectedLibraryId = response.userDefaultLibraryId
        }
        phase = .signedIn
        await loadLibraries()
    }

    func signOut() async {
        await player.stop()
        PlayerController.clearLastPlayed()
        await client.logout()
        clearSessionData()
        phase = .signedOut
    }

    private func handleAuthenticationLost() {
        guard phase == .signedIn else { return }
        Task { await player.stop() }
        clearSessionData()
        errorMessage = "Your session expired. Please sign in again."
        phase = .signedOut
    }

    private func clearSessionData() {
        user = nil
        libraries = []
        progressByItem = [:]
        bookmarksByItem = [:]
        syncQueue.removeAll()
        DiskCache.remove(key: "user")
        DiskCache.remove(key: "libraries")
    }

    // MARK: Data loading

    func refreshUser() async {
        do {
            let user = try await client.send(API.me())
            apply(user: user)
        } catch {
            // Offline: keep the cached user.
        }
    }

    func loadLibraries() async {
        do {
            let response = try await client.send(API.libraries())
            let bookLibraries = response.libraries
                .filter(\.isBookLibrary)
                .sorted { ($0.displayOrder ?? 0) < ($1.displayOrder ?? 0) }
            libraries = bookLibraries
            DiskCache.save(bookLibraries, key: "libraries")
            if let selected = settings.selectedLibraryId, bookLibraries.contains(where: { $0.id == selected }) == false {
                settings.selectedLibraryId = bookLibraries.first?.id
            } else if settings.selectedLibraryId == nil {
                settings.selectedLibraryId = bookLibraries.first?.id
            }
        } catch {
            if libraries.isEmpty {
                libraries = DiskCache.load([Library].self, key: "libraries") ?? []
            }
        }
    }

    func selectLibrary(_ library: Library) {
        settings.selectedLibraryId = library.id
    }

    private func apply(user: ABSUser) {
        var stripped = user
        stripped.accessToken = nil
        stripped.refreshToken = nil
        stripped.token = nil
        self.user = stripped
        var progressMap: [String: MediaProgress] = [:]
        for entry in user.mediaProgress ?? [] where entry.episodeId == nil {
            progressMap[entry.libraryItemId] = entry
        }
        // Keep newer local progress for items with pending offline syncs.
        for (itemId, local) in progressByItem where syncQueue.pendingPosition(for: itemId) != nil {
            progressMap[itemId] = local
        }
        progressByItem = progressMap
        var bookmarkMap: [String: [Bookmark]] = [:]
        for bookmark in user.bookmarks ?? [] {
            bookmarkMap[bookmark.libraryItemId, default: []].append(bookmark)
        }
        bookmarksByItem = bookmarkMap.mapValues { $0.sorted { $0.time < $1.time } }
        contentVersion += 1
        DiskCache.save(stripped, key: "user")
    }

    private func restoreCachedState() {
        if let cachedUser = DiskCache.load(ABSUser.self, key: "user") {
            apply(user: cachedUser)
        }
        libraries = DiskCache.load([Library].self, key: "libraries") ?? []
        if let lastPlayed = PlayerController.loadLastPlayed() {
            let time = resumePosition(for: lastPlayed.item.id) ?? lastPlayed.time
            player.prepare(lastPlayed.item, at: time)
        }
    }

    // MARK: Progress

    func mediaProgress(for itemId: String) -> MediaProgress? {
        progressByItem[itemId]
    }

    func resumePosition(for itemId: String) -> Double? {
        if let pending = syncQueue.pendingPosition(for: itemId) { return pending }
        guard let entry = progressByItem[itemId], entry.isFinished != true else { return nil }
        return entry.currentTime
    }

    private func recordLocalProgress(itemId: String, currentTime: Double, duration: Double, finished: Bool) {
        var entry = progressByItem[itemId] ?? MediaProgress(libraryItemId: itemId)
        entry.currentTime = currentTime
        entry.duration = duration
        entry.progress = duration > 0 ? min(1, currentTime / duration) : 0
        entry.isFinished = finished ? true : entry.isFinished
        entry.lastUpdate = Date().timeIntervalSince1970 * 1000
        progressByItem[itemId] = entry
    }

    func setFinished(_ item: LibraryItem, finished: Bool) async {
        let duration = item.duration
        let payload = ProgressUpdatePayload(
            currentTime: finished ? duration : 0,
            duration: duration,
            progress: finished ? 1 : 0,
            isFinished: finished
        )
        var entry = progressByItem[item.id] ?? MediaProgress(libraryItemId: item.id)
        entry.isFinished = finished
        entry.progress = finished ? 1 : 0
        entry.currentTime = finished ? duration : 0
        progressByItem[item.id] = entry
        contentVersion += 1
        do {
            _ = try await client.send(API.updateProgress(itemId: item.id, payload: payload))
        } catch {
            syncQueue.enqueue(.progress(itemId: item.id, currentTime: payload.currentTime ?? 0, duration: duration, isFinished: finished))
        }
    }

    // MARK: Bookmarks

    func bookmarkList(for itemId: String) -> [Bookmark] {
        bookmarksByItem[itemId] ?? []
    }

    func addBookmark(itemId: String, time: Double, title: String) async {
        let rounded = time.rounded(.down)
        guard bookmarkList(for: itemId).contains(where: { $0.time == rounded }) == false else { return }
        let bookmark = Bookmark(libraryItemId: itemId, title: title, time: rounded, createdAt: Date().timeIntervalSince1970 * 1000)
        bookmarksByItem[itemId, default: []].append(bookmark)
        bookmarksByItem[itemId]?.sort { $0.time < $1.time }
        do {
            _ = try await client.send(API.createBookmark(itemId: itemId, time: rounded, title: title))
        } catch {
            syncQueue.enqueue(.createBookmark(itemId: itemId, time: rounded, title: title))
        }
    }

    func renameBookmark(_ bookmark: Bookmark, to title: String) async {
        guard let index = bookmarksByItem[bookmark.libraryItemId]?.firstIndex(of: bookmark) else { return }
        bookmarksByItem[bookmark.libraryItemId]?[index].title = title
        do {
            _ = try await client.send(API.updateBookmark(itemId: bookmark.libraryItemId, time: bookmark.time, title: title))
        } catch {
            syncQueue.enqueue(.updateBookmark(itemId: bookmark.libraryItemId, time: bookmark.time, title: title))
        }
    }

    func deleteBookmark(_ bookmark: Bookmark) async {
        bookmarksByItem[bookmark.libraryItemId]?.removeAll { $0.time == bookmark.time }
        do {
            _ = try await client.send(API.deleteBookmark(itemId: bookmark.libraryItemId, time: bookmark.time))
        } catch ABSError.http(let status, _) where status == 404 {
            // Already gone on the server.
        } catch {
            syncQueue.enqueue(.deleteBookmark(itemId: bookmark.libraryItemId, time: bookmark.time))
        }
    }
}
