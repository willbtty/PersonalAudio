import AVFoundation
import Foundation
import Observation
import UIKit

/// The single playback engine.
///
/// * One `AVPlayerItem` per audio file, played through an `AVQueuePlayer`; "book time" is mapped
///   to (file, offset) by `TrackTimeline`.
/// * Streams use `/public/session/{id}/track/{n}`, which is authorized by the open playback
///   session rather than the (1-hour) access token, so long listening sessions never break.
/// * When the connection manager switches address (e.g. home URL → Tailscale), the queue is
///   rebuilt on the new address at the current position.
/// * Progress syncs to the server every 15 s and on pause; offline listening is recorded as a
///   local session and uploaded later.
@Observable
final class PlayerController {
    enum Source: Equatable {
        case stream(sessionId: String, baseURL: URL, transcode: Bool)
        case local(directory: URL, fileNames: [String])
    }

    // MARK: Observable state

    private(set) var item: LibraryItem?
    private(set) var chapters: [Chapter] = []
    private(set) var duration: Double = 0
    private(set) var currentTime: Double = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var isLoading = false
    private(set) var rate: Float = 1
    private(set) var source: Source?
    var errorMessage: String?
    var isNowPlayingPresented = false
    let sleepTimer = SleepTimer()

    var hasItem: Bool { item != nil }
    /// Loading a session or waiting for the stream to start: show a spinner.
    var isBusy: Bool { isLoading || isAwaitingStart }
    var isLocalPlayback: Bool {
        if case .local = source { return true }
        return false
    }

    var currentChapterIndex: Int? { ChapterMath.index(at: currentTime, in: chapters) }

    var currentChapter: Chapter? {
        guard let index = currentChapterIndex, chapters.indices.contains(index) else { return nil }
        return chapters[index]
    }

    var chapterElapsed: Double {
        guard let chapter = currentChapter else { return currentTime }
        return min(max(0, currentTime - chapter.start), chapter.duration)
    }

    var chapterDuration: Double { currentChapter?.duration ?? duration }

    /// Wall-clock time left in the book at the current speed.
    var remainingInBook: Double { max(0, duration - currentTime) / Double(max(rate, 0.25)) }

    var progressFraction: Double { duration > 0 ? min(1, currentTime / duration) : 0 }

    // MARK: Hooks (set by AppModel)

    /// Downloaded copy of an item, if any.
    @ObservationIgnored var downloadProvider: ((String) -> DownloadedBook?)?
    /// Best known resume position for an item (server progress / pending offline progress).
    @ObservationIgnored var resumePositionProvider: ((String) -> Double?)?
    /// Called whenever progress is recorded locally (itemId, time, duration, finished).
    @ObservationIgnored var onProgress: ((String, Double, Double, Bool) -> Void)?

    // MARK: Dependencies & engine

    @ObservationIgnored private let client: ABSClient
    @ObservationIgnored private let connection: ConnectionManager
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let syncQueue: PendingSyncQueue
    @ObservationIgnored private let images: ImageLoader
    @ObservationIgnored private let nowPlaying = NowPlayingCenter()
    @ObservationIgnored private let player = AVQueuePlayer()

    @ObservationIgnored private var tracks: [AudioTrack] = []
    @ObservationIgnored private var timeline = TrackTimeline(tracks: [])
    @ObservationIgnored private var playerItemTracks: [ObjectIdentifier: Int] = [:]
    @ObservationIgnored private var itemStatusObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    @ObservationIgnored private var currentTrackIndex = 0
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var playerObservations: [NSKeyValueObservation] = []
    @ObservationIgnored private var notificationTokens: [any NSObjectProtocol] = []

    @ObservationIgnored private var serverSessionId: String?
    @ObservationIgnored private var localSession: LocalPlaybackSession?
    @ObservationIgnored private var listenedSinceSync: Double = 0
    @ObservationIgnored private var lastTick: Date?
    @ObservationIgnored private var lastSyncAt = Date.distantPast
    @ObservationIgnored private var pausedAt: Date?
    @ObservationIgnored private var lastChapterIndex: Int?
    @ObservationIgnored private var sleepChapterEnd: Double?
    @ObservationIgnored private var failureRecoveryAttempts = 0
    @ObservationIgnored private var isRecovering = false
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var pendingSeekSync: Task<Void, Never>?
    /// Offset to seek to once the first item of a rebuilt queue is ready to play.
    @ObservationIgnored private var pendingInitialSeek: (item: ObjectIdentifier, offset: Double)?
    @ObservationIgnored private var isSeeking = false
    /// True while a rebuilt queue waits for its first file to load and seek before playing.
    private(set) var isAwaitingStart = false

    static let supportedMimeTypes = [
        "audio/mpeg", "audio/mp4", "audio/aac", "audio/flac", "audio/wav", "audio/x-aiff", "audio/x-caf",
    ]

    init(client: ABSClient, connection: ConnectionManager, settings: AppSettings, syncQueue: PendingSyncQueue, images: ImageLoader) {
        self.client = client
        self.connection = connection
        self.settings = settings
        self.syncQueue = syncQueue
        self.images = images
        rate = settings.defaultPlaybackRate
        player.automaticallyWaitsToMinimizeStalling = true
        player.actionAtItemEnd = .advance
        observePlayer()
        observeNotifications()
        configureRemoteCommands()
    }

    // MARK: Starting playback

    /// Shows an item in the mini player without starting a server session (used to restore the
    /// last-played book at launch).
    func prepare(_ item: LibraryItem, at time: Double) {
        guard self.item == nil else { return }
        configure(item: item, tracks: item.media.tracks ?? [], chapters: item.media.chapters ?? [], duration: item.duration)
        currentTime = min(max(0, time), duration)
        lastChapterIndex = currentChapterIndex
        loadArtwork()
    }

    /// Plays an item, from `startTime` or from the last known position.
    func play(_ item: LibraryItem, from startTime: Double? = nil) async {
        if self.item?.id == item.id, source != nil {
            if let startTime { seek(to: startTime) }
            resume()
            return
        }
        let preparedTime = self.item?.id == item.id ? currentTime : nil
        await stop()

        isLoading = true
        errorMessage = nil
        configure(item: item, tracks: item.media.tracks ?? [], chapters: item.media.chapters ?? [], duration: item.duration)
        defer { isLoading = false }

        let knownPosition = startTime ?? preparedTime ?? resumePositionProvider?(item.id)
        if let download = downloadProvider?(item.id) {
            startLocal(download, at: knownPosition)
        } else {
            await startStream(item, at: knownPosition)
        }
    }

    private func startStream(_ item: LibraryItem, at startTime: Double?) async {
        do {
            let session = try await openServerSession(itemId: item.id)
            guard let baseURL = connection.activeBaseURL else { throw ABSError.offline }
            configure(
                item: session.libraryItem ?? item,
                tracks: session.audioTracks,
                chapters: session.chapters.isEmpty ? (item.media.chapters ?? []) : session.chapters,
                duration: session.duration
            )
            serverSessionId = session.id
            source = .stream(sessionId: session.id, baseURL: baseURL, transcode: session.isTranscode)
            startEngine(at: startTime ?? session.currentTime)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            source = nil
            isPlaying = false
        }
    }

    private func openServerSession(itemId: String) async throws -> PlaybackSession {
        let request = PlayRequest(
            deviceInfo: DeviceIdentity.payload(),
            forceDirectPlay: false,
            forceTranscode: false,
            supportedMimeTypes: Self.supportedMimeTypes,
            mediaPlayer: "AVPlayer"
        )
        return try await client.send(API.play(itemId: itemId, request: request))
    }

    private func startLocal(_ download: DownloadedBook, at startTime: Double?) {
        configure(item: download.item, tracks: download.tracks, chapters: download.item.media.chapters ?? [], duration: download.item.duration)
        source = .local(directory: download.directory, fileNames: download.fileNames)
        let start = startTime ?? 0
        let now = Date()
        localSession = LocalPlaybackSession(
            id: UUID().uuidString.lowercased(),
            userId: nil,
            libraryId: download.item.libraryId,
            libraryItemId: download.item.id,
            mediaType: "book",
            displayTitle: download.item.title,
            displayAuthor: download.item.authorLine,
            duration: duration,
            playMethod: PlayMethod.local.rawValue,
            mediaPlayer: "AVPlayer",
            deviceInfo: DeviceIdentity.payload(),
            startTime: start,
            currentTime: start,
            timeListening: 0,
            startedAt: now.timeIntervalSince1970 * 1000,
            updatedAt: now.timeIntervalSince1970 * 1000,
            date: Self.dayFormatter.string(from: now),
            dayOfWeek: Self.weekdayFormatter.string(from: now)
        )
        startEngine(at: start)
    }

    private func configure(item: LibraryItem, tracks: [AudioTrack], chapters: [Chapter], duration: Double) {
        let previousId = self.item?.id
        self.item = item
        self.tracks = tracks.sorted { $0.startOffset < $1.startOffset }
        timeline = TrackTimeline(tracks: self.tracks)
        self.duration = duration > 0 ? duration : timeline.duration
        self.chapters = ChapterMath.effectiveChapters(chapters: chapters, tracks: self.tracks, duration: self.duration)
        if previousId != item.id {
            loadArtwork()
        }
    }

    private func startEngine(at time: Double) {
        configureAudioSession()
        failureRecoveryAttempts = 0
        lastSyncAt = Date()
        listenedSinceSync = 0
        pausedAt = nil
        player.defaultRate = rate
        rebuildQueue(at: time, play: true)
        saveLastPlayed()
    }

    // MARK: Transport

    func togglePlayPause() {
        if isPlaying || isAwaitingStart { pause() } else { resume() }
    }

    func pause() {
        if isAwaitingStart {
            isAwaitingStart = false
            pausedAt = Date()
        }
        player.pause()
    }

    func resume() {
        guard let item else { return }
        guard source != nil else {
            Task { await self.play(item, from: currentTime) }
            return
        }
        if pendingInitialSeek != nil {
            isAwaitingStart = true
            return
        }
        if let pausedAt {
            let pausedFor = Date().timeIntervalSince(pausedAt)
            if case .stream = source, pausedFor > 20 * 60 {
                // The server may have dropped an idle session; open a fresh one.
                let time = currentTime - smartRewindAmount(pausedFor: pausedFor)
                Task { await self.reopenServerSession(at: time, play: true) }
                return
            }
            if settings.smartRewind {
                let rewind = smartRewindAmount(pausedFor: pausedFor)
                if rewind > 0 { seek(to: currentTime - rewind) }
            }
        }
        configureAudioSession()
        player.volume = 1
        if player.items().isEmpty {
            // Finished (or never loaded): start again from the current position or the top.
            rebuildQueue(at: currentTime >= duration - 1 ? 0 : currentTime, play: true)
        } else {
            player.play()
        }
        pausedAt = nil
    }

    private func smartRewindAmount(pausedFor: TimeInterval) -> Double {
        guard settings.smartRewind else { return 0 }
        switch pausedFor {
        case ..<10: return 0
        case ..<60: return 2
        case ..<(10 * 60): return 5
        case ..<(60 * 60): return 10
        default: return 20
        }
    }

    func skipForward() {
        seek(to: currentTime + settings.skipForwardInterval)
    }

    func skipBackward() {
        seek(to: currentTime - settings.skipBackwardInterval)
    }

    func nextChapter() {
        guard let index = currentChapterIndex, index + 1 < chapters.count else { return }
        seek(to: chapters[index + 1].start)
    }

    func previousChapter() {
        guard let index = currentChapterIndex else { return }
        if chapterElapsed > 3 || index == 0 {
            seek(to: chapters[index].start)
        } else {
            seek(to: chapters[index - 1].start)
        }
    }

    func seek(to time: Double) {
        guard hasItem else { return }
        let clamped = min(max(0, time), max(0, duration - 0.5))
        currentTime = clamped
        guard source != nil else { return }
        let position = timeline.position(at: clamped)
        if position.trackIndex == currentTrackIndex, let current = player.currentItem {
            if let pending = pendingInitialSeek, pending.item == ObjectIdentifier(current) {
                // Not ready yet: just change where it will start.
                pendingInitialSeek = (pending.item, position.offset)
            } else {
                isSeeking = true
                player.seek(
                    to: CMTime(seconds: position.offset, preferredTimescale: 1000),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero
                ) { @Sendable [weak self] _ in
                    Task { @MainActor [weak self] in self?.isSeeking = false }
                }
            }
        } else {
            rebuildQueue(at: clamped, play: isPlaying)
        }
        if sleepTimer.mode == .endOfChapter {
            sleepChapterEnd = currentChapter?.end
        }
        updateNowPlaying()
        scheduleSeekSync()
    }

    func setRate(_ newRate: Float) {
        rate = min(max(newRate, 0.5), 3.0)
        player.defaultRate = rate
        if player.timeControlStatus != .paused {
            player.rate = rate
        }
        settings.defaultPlaybackRate = rate
        updateNowPlaying()
    }

    func startSleepTimer(minutes: Int) {
        sleepTimer.start(minutes: minutes)
        sleepChapterEnd = nil
        player.volume = 1
    }

    func startSleepTimerAtEndOfChapter() {
        sleepTimer.startEndOfChapter()
        sleepChapterEnd = currentChapter?.end
        player.volume = 1
    }

    func cancelSleepTimer() {
        sleepTimer.cancel()
        sleepChapterEnd = nil
        player.volume = 1
    }

    /// Stops playback, syncs and closes the server session, and clears the player.
    func stop() async {
        guard item != nil else { return }
        player.pause()
        await syncProgress()
        if let sessionId = serverSessionId {
            let payload = SessionSyncPayload(currentTime: currentTime, timeListened: 0, duration: duration)
            _ = try? await client.send(API.closeSession(id: sessionId, payload: payload))
        }
        tearDownQueue()
        serverSessionId = nil
        localSession = nil
        source = nil
        item = nil
        chapters = []
        tracks = []
        timeline = TrackTimeline(tracks: [])
        currentTime = 0
        duration = 0
        isPlaying = false
        isBuffering = false
        cancelSleepTimer()
        nowPlaying.clear()
    }

    /// Called when the user deletes a download or signs out.
    func stopIfPlaying(itemId: String) async {
        if item?.id == itemId { await stop() }
    }

    func settingsChanged() {
        nowPlaying.updateSkipIntervals(forward: settings.skipForwardInterval, backward: settings.skipBackwardInterval)
        updateNowPlaying()
    }

    // MARK: Queue management

    private func rebuildQueue(at time: Double, play: Bool) {
        tearDownQueue()
        let position = timeline.position(at: time)
        currentTrackIndex = position.trackIndex
        currentTime = timeline.time(trackIndex: position.trackIndex, offset: position.offset)
        guard let first = makePlayerItem(trackIndex: position.trackIndex) else {
            errorMessage = "This book has no playable audio."
            return
        }
        pendingInitialSeek = position.offset > 0.25 ? (ObjectIdentifier(first), position.offset) : nil
        player.insert(first, after: nil)
        appendUpcomingItems()
        lastChapterIndex = currentChapterIndex
        if pendingInitialSeek != nil {
            // Start playing only after the seek, so the first second of the file never plays.
            isAwaitingStart = play
        } else if play {
            player.play()
        }
        updateNowPlaying()
    }

    private func tearDownQueue() {
        pendingInitialSeek = nil
        isAwaitingStart = false
        isSeeking = false
        player.removeAllItems()
        playerItemTracks.removeAll()
        itemStatusObservations.values.forEach { $0.invalidate() }
        itemStatusObservations.removeAll()
    }

    /// Keeps the current file plus the next two queued so track changes are gapless without
    /// creating hundreds of player items for books split into many files.
    private func appendUpcomingItems() {
        let queued = player.items().compactMap { playerItemTracks[ObjectIdentifier($0)] }
        guard var next = queued.max().map({ $0 + 1 }) else { return }
        while next < tracks.count, next <= currentTrackIndex + 2 {
            if let item = makePlayerItem(trackIndex: next) {
                player.insert(item, after: nil)
            }
            next += 1
        }
    }

    private func makePlayerItem(trackIndex: Int) -> AVPlayerItem? {
        guard tracks.indices.contains(trackIndex), let url = url(forTrack: trackIndex) else { return nil }
        var options: [String: Any] = [:]
        if case .stream(_, _, let transcode) = source, !transcode, let mimeType = tracks[trackIndex].mimeType {
            // The public track route has no file extension; tell AVFoundation what it is.
            options[AVURLAssetOverrideMIMETypeKey] = mimeType
        }
        let asset = AVURLAsset(url: url, options: options)
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.audioTimePitchAlgorithm = .timeDomain
        let id = ObjectIdentifier(playerItem)
        playerItemTracks[id] = trackIndex
        itemStatusObservations[id] = playerItem.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] observed, _ in
            switch observed.status {
            case .failed:
                let message = observed.error?.localizedDescription
                Task { @MainActor [weak self] in
                    self?.handlePlaybackFailure(message: message)
                }
            case .readyToPlay:
                Task { @MainActor [weak self] in
                    self?.playerItemBecameReady(id)
                }
            default:
                break
            }
        }
        return playerItem
    }

    private func url(forTrack index: Int) -> URL? {
        switch source {
        case .stream(let sessionId, let baseURL, let transcode):
            let track = tracks[index]
            if transcode, let contentURL = track.contentUrl {
                // HLS transcode: the playlist needs the access token.
                var url = baseURL.appendingAPIPath(contentURL)
                if let token = client.tokens?.accessToken {
                    url = url.appending(queryItems: [URLQueryItem(name: "token", value: token)])
                }
                return url
            }
            let trackNumber = track.index ?? (index + 1)
            return baseURL.appendingAPIPath("public/session/\(sessionId)/track/\(trackNumber)")
        case .local(let directory, let fileNames):
            guard fileNames.indices.contains(index) else { return nil }
            return directory.appending(path: fileNames[index])
        case nil:
            return nil
        }
    }

    // MARK: Observation

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { @Sendable [weak self] time in
            let seconds = time.seconds
            MainActor.assumeIsolated {
                self?.tick(itemSeconds: seconds)
            }
        }

        playerObservations.append(player.observe(\.timeControlStatus, options: [.new]) { @Sendable [weak self] _, _ in
            Task { @MainActor [weak self] in self?.timeControlStatusChanged() }
        })
        playerObservations.append(player.observe(\.currentItem, options: [.new]) { @Sendable [weak self] _, _ in
            Task { @MainActor [weak self] in self?.currentItemChanged() }
        })
    }

    private func observeNotifications() {
        let center = NotificationCenter.default

        notificationTokens.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { @Sendable [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            MainActor.assumeIsolated {
                self?.handleInterruption(typeValue: type, optionsValue: options)
            }
        })

        notificationTokens.append(center.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { @Sendable [weak self] note in
            guard let object = note.object as AnyObject? else { return }
            let id = ObjectIdentifier(object)
            MainActor.assumeIsolated {
                self?.playerItemDidFinish(id)
            }
        })

        notificationTokens.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { @Sendable [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.syncProgress() }
            }
        })
    }

    private func timeControlStatusChanged() {
        let wasPlaying = isPlaying
        switch player.timeControlStatus {
        case .playing:
            isPlaying = true
            isBuffering = false
            failureRecoveryAttempts = 0
        case .waitingToPlayAtSpecifiedRate:
            isPlaying = true
            isBuffering = player.reasonForWaitingToPlay != AVPlayer.WaitingReason.noItemToPlay
        case .paused:
            isPlaying = false
            isBuffering = false
        @unknown default:
            break
        }
        if wasPlaying != isPlaying {
            lastTick = isPlaying ? Date() : nil
            if !isPlaying {
                pausedAt = Date()
                Task { await self.syncProgress() }
            }
            updateNowPlaying()
        }
    }

    private func currentItemChanged() {
        guard let current = player.currentItem, let index = playerItemTracks[ObjectIdentifier(current)] else { return }
        currentTrackIndex = index
        // Forget items that have already played.
        let live = Set(player.items().map(ObjectIdentifier.init))
        for key in playerItemTracks.keys where !live.contains(key) {
            playerItemTracks[key] = nil
            itemStatusObservations[key]?.invalidate()
            itemStatusObservations[key] = nil
        }
        appendUpcomingItems()
    }

    private func playerItemBecameReady(_ id: ObjectIdentifier) {
        guard let pending = pendingInitialSeek, pending.item == id,
              let current = player.currentItem, ObjectIdentifier(current) == id else { return }
        pendingInitialSeek = nil
        isSeeking = true
        current.seek(
            to: CMTime(seconds: pending.offset, preferredTimescale: 1000),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSeeking = false
                if self.isAwaitingStart {
                    self.isAwaitingStart = false
                    self.player.play()
                }
            }
        }
    }

    private func playerItemDidFinish(_ id: ObjectIdentifier) {
        guard let index = playerItemTracks[id], index == tracks.count - 1 else { return }
        reachedEnd()
    }

    private func tick(itemSeconds: Double) {
        guard hasItem, source != nil, let current = player.currentItem,
              let index = playerItemTracks[ObjectIdentifier(current)] else { return }
        currentTrackIndex = index
        if pendingInitialSeek == nil, !isSeeking {
            let offset = itemSeconds.isFinite ? itemSeconds : 0
            currentTime = min(timeline.time(trackIndex: index, offset: offset), duration)
        }

        let now = Date()
        if isPlaying, !isBuffering, let lastTick {
            let elapsed = min(now.timeIntervalSince(lastTick), 5)
            listenedSinceSync += elapsed
            let (volume, expired) = sleepTimer.advance(by: elapsed)
            player.volume = volume
            if expired {
                pause()
                player.volume = 1
            }
        }
        lastTick = isPlaying ? now : nil

        if let end = sleepChapterEnd, sleepTimer.mode == .endOfChapter, isPlaying, currentTime >= end - 0.6 {
            cancelSleepTimer()
            pause()
            seek(to: end)
        }

        if currentChapterIndex != lastChapterIndex {
            lastChapterIndex = currentChapterIndex
            updateNowPlaying()
        }

        if isPlaying, now.timeIntervalSince(lastSyncAt) >= 15 {
            Task { await self.syncProgress() }
        }
    }

    private func handleInterruption(typeValue: UInt?, optionsValue: UInt?) {
        guard let typeValue, let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
        switch type {
        case .began:
            resumeAfterInterruption = isPlaying
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue ?? 0)
            if resumeAfterInterruption, options.contains(.shouldResume) {
                resume()
            }
            resumeAfterInterruption = false
        @unknown default:
            break
        }
    }

    private func reachedEnd() {
        guard let item else { return }
        currentTime = duration
        isPlaying = false
        pausedAt = Date()
        onProgress?(item.id, duration, duration, true)
        Task {
            await self.syncProgress()
            let payload = ProgressUpdatePayload(currentTime: duration, duration: duration, progress: 1, isFinished: true)
            do {
                _ = try await client.send(API.updateProgress(itemId: item.id, payload: payload))
            } catch {
                syncQueue.enqueue(.progress(itemId: item.id, currentTime: duration, duration: duration, isFinished: true))
            }
        }
        updateNowPlaying()
    }

    // MARK: Failover & recovery

    /// The connection manager moved to a different address.
    func activeAddressChanged(to address: ServerAddress?) {
        guard case .stream(let sessionId, let oldBase, let transcode) = source, let address, address.url != oldBase else { return }
        source = .stream(sessionId: sessionId, baseURL: address.url, transcode: transcode)
        let config = connection.configuration
        let oldPriority = config.addresses.firstIndex { $0.url == oldBase } ?? Int.max
        let newPriority = config.priority(of: address) ?? Int.max
        if newPriority > oldPriority || !isPlaying || isBuffering {
            // Failing over (the old address is gone) or idle: switch right away.
            rebuildQueue(at: currentTime, play: isPlaying)
        }
        // Failing *back* to a better address while the current one still works: leave the
        // current file playing; upcoming files and the next seek use the new address.
    }

    private func handlePlaybackFailure(message: String?) {
        guard !isRecovering, let item else { return }
        guard case .stream(_, let baseURL, _) = source else {
            errorMessage = "Couldn't play the downloaded file. Try deleting and re-downloading it."
            return
        }
        guard failureRecoveryAttempts < 3 else {
            errorMessage = message ?? "Playback failed."
            return
        }
        failureRecoveryAttempts += 1
        isRecovering = true
        let time = currentTime
        let attempt = failureRecoveryAttempts
        Task {
            defer { self.isRecovering = false }
            guard await self.connection.reportFailure(baseURL: baseURL) != nil else {
                self.errorMessage = "Lost connection to your server."
                self.isPlaying = false
                return
            }
            guard self.item?.id == item.id else { return }
            if attempt >= 2 {
                await self.reopenServerSession(at: time, play: true)
            } else if case .stream(let sessionId, _, let transcode) = self.source, let base = self.connection.activeBaseURL {
                self.source = .stream(sessionId: sessionId, baseURL: base, transcode: transcode)
                self.rebuildQueue(at: time, play: true)
            }
        }
    }

    private func reopenServerSession(at time: Double, play: Bool) async {
        guard let item else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let session = try await openServerSession(itemId: item.id)
            guard let baseURL = connection.activeBaseURL else { throw ABSError.offline }
            serverSessionId = session.id
            source = .stream(sessionId: session.id, baseURL: baseURL, transcode: session.isTranscode)
            configureAudioSession()
            pausedAt = nil
            rebuildQueue(at: time, play: play)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    // MARK: Progress sync

    private func scheduleSeekSync() {
        pendingSeekSync?.cancel()
        pendingSeekSync = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.syncProgress()
        }
    }

    func syncProgress() async {
        guard let item, source != nil else { return }
        let time = currentTime
        let listened = listenedSinceSync
        listenedSinceSync = 0
        lastSyncAt = Date()
        onProgress?(item.id, time, duration, false)
        saveLastPlayed()

        switch source {
        case .stream:
            guard let sessionId = serverSessionId else { return }
            let payload = SessionSyncPayload(currentTime: time, timeListened: listened, duration: duration)
            do {
                _ = try await client.send(API.syncSession(id: sessionId, payload: payload))
                syncQueue.removeProgress(for: item.id)
            } catch {
                syncQueue.enqueue(.progress(itemId: item.id, currentTime: time, duration: duration, isFinished: false))
            }
        case .local:
            guard var session = localSession else { return }
            session.currentTime = time
            session.timeListening += listened
            session.updatedAt = Date().timeIntervalSince1970 * 1000
            localSession = session
            if connection.activeAddress == nil {
                syncQueue.enqueue(.localSession(session))
                return
            }
            do {
                _ = try await client.send(API.syncLocalSession(session))
                syncQueue.removeLocalSession(id: session.id)
            } catch {
                syncQueue.enqueue(.localSession(session))
            }
        case nil:
            break
        }
    }

    // MARK: Now Playing & audio session

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
        try? session.setActive(true)
    }

    private func configureRemoteCommands() {
        nowPlaying.configure(
            handlers: NowPlayingCenter.Handlers(
                play: { [weak self] in self?.resume() },
                pause: { [weak self] in self?.pause() },
                togglePlayPause: { [weak self] in self?.togglePlayPause() },
                skipForward: { [weak self] in self?.skipForward() },
                skipBackward: { [weak self] in self?.skipBackward() },
                seek: { [weak self] position in self?.seekFromRemote(position) },
                changeRate: { [weak self] rate in self?.setRate(rate) },
                nextChapter: { [weak self] in self?.nextChapter() },
                previousChapter: { [weak self] in self?.previousChapter() }
            ),
            skipForward: settings.skipForwardInterval,
            skipBackward: settings.skipBackwardInterval
        )
    }

    /// Lock-screen scrubbing is relative to the chapter when chapter progress is shown there.
    private func seekFromRemote(_ position: Double) {
        if usesChapterProgressOnLockScreen, let chapter = currentChapter {
            seek(to: chapter.start + position)
        } else {
            seek(to: position)
        }
    }

    private var usesChapterProgressOnLockScreen: Bool {
        settings.lockScreenUsesChapterProgress && chapters.count > 1
    }

    private func updateNowPlaying() {
        guard let item else {
            nowPlaying.clear()
            return
        }
        let chapterMode = usesChapterProgressOnLockScreen
        let chapterTitle = currentChapter?.title
        nowPlaying.update(NowPlayingCenter.Snapshot(
            itemId: item.id,
            title: chapterMode ? (chapterTitle ?? item.title) : item.title,
            album: chapterMode ? item.authorLine : item.title,
            artist: chapterMode ? item.title : item.authorLine,
            elapsed: chapterMode ? chapterElapsed : currentTime,
            duration: chapterMode ? chapterDuration : duration,
            rate: rate,
            isPlaying: isPlaying,
            chapterNumber: currentChapterIndex.map { $0 + 1 },
            chapterCount: chapters.isEmpty ? nil : chapters.count
        ))
    }

    private func loadArtwork() {
        guard let item else { return }
        let itemId = item.id
        Task {
            let image = await images.cover(itemId: itemId, width: 600)
            guard self.item?.id == itemId else { return }
            nowPlaying.setArtwork(image, itemId: itemId)
            updateNowPlaying()
        }
    }

    // MARK: Last played (restores the mini player at launch)

    nonisolated struct LastPlayed: Codable, Sendable {
        var item: LibraryItem
        var time: Double
    }

    private func saveLastPlayed() {
        guard let item else { return }
        DiskCache.save(LastPlayed(item: item, time: currentTime), key: "lastPlayed")
    }

    static func loadLastPlayed() -> LastPlayed? {
        DiskCache.load(LastPlayed.self, key: "lastPlayed")
    }

    static func clearLastPlayed() {
        DiskCache.remove(key: "lastPlayed")
    }

    // MARK: Formatters

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let weekdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE"
        return formatter
    }()
}
