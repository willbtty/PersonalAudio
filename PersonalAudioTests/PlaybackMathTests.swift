import Foundation
import Testing
@testable import PersonalAudio

struct TrackTimelineTests {
    let tracks = [
        AudioTrack(index: 1, startOffset: 0, duration: 100),
        AudioTrack(index: 2, startOffset: 100, duration: 50),
        AudioTrack(index: 3, startOffset: 150, duration: 200),
    ]

    @Test func mapsBookTimeToTrackAndOffset() {
        let timeline = TrackTimeline(tracks: tracks)
        #expect(timeline.duration == 350)
        #expect(timeline.position(at: 0) == .init(trackIndex: 0, offset: 0))
        #expect(timeline.position(at: 99.5) == .init(trackIndex: 0, offset: 99.5))
        #expect(timeline.position(at: 100) == .init(trackIndex: 1, offset: 0))
        #expect(timeline.position(at: 175) == .init(trackIndex: 2, offset: 25))
    }

    @Test func clampsOutOfRangeTimes() {
        let timeline = TrackTimeline(tracks: tracks)
        #expect(timeline.position(at: -10) == .init(trackIndex: 0, offset: 0))
        #expect(timeline.position(at: 10_000) == .init(trackIndex: 2, offset: 200))
    }

    @Test func mapsBackToBookTime() {
        let timeline = TrackTimeline(tracks: tracks)
        #expect(timeline.time(trackIndex: 2, offset: 25) == 175)
    }

    @Test func fillsMissingStartOffsets() {
        let timeline = TrackTimeline(tracks: [
            AudioTrack(index: 1, startOffset: 0, duration: 10),
            AudioTrack(index: 2, startOffset: 0, duration: 20),
        ])
        #expect(timeline.starts == [0, 10])
        #expect(timeline.duration == 30)
    }
}

struct ChapterMathTests {
    let chapters = [
        Chapter(start: 0, end: 60, title: "One"),
        Chapter(start: 60, end: 120, title: "Two"),
        Chapter(start: 120, end: 200, title: "Three"),
    ]

    @Test func findsCurrentChapter() {
        #expect(ChapterMath.index(at: 0, in: chapters) == 0)
        #expect(ChapterMath.index(at: 59.9, in: chapters) == 0)
        #expect(ChapterMath.index(at: 60, in: chapters) == 1)
        #expect(ChapterMath.index(at: 500, in: chapters) == 2)
        #expect(ChapterMath.index(at: 5, in: []) == nil)
    }

    @Test func synthesizesChaptersFromFiles() {
        let tracks = [
            AudioTrack(index: 1, startOffset: 0, duration: 30, title: "Part 01.mp3"),
            AudioTrack(index: 2, startOffset: 30, duration: 40, title: "Part 02.mp3"),
        ]
        let result = ChapterMath.effectiveChapters(chapters: [], tracks: tracks, duration: 70)
        #expect(result.map(\.title) == ["Part 01", "Part 02"])
        #expect(result.last?.end == 70)
    }
}

struct SleepTimerTests {
    @Test func fadesOutAndExpires() {
        let timer = SleepTimer()
        timer.start(minutes: 1)
        var result = timer.advance(by: 45)
        #expect(result.volume == 1)
        #expect(result.expired == false)
        result = timer.advance(by: 10)
        #expect(result.volume == 0.5)
        result = timer.advance(by: 6)
        #expect(result.expired)
        #expect(timer.isActive == false)
    }

    @Test func extendsTheCountdown() {
        let timer = SleepTimer()
        timer.start(minutes: 5)
        timer.extend(minutes: 10)
        let remaining = try? #require(timer.remaining)
        #expect(remaining == TimeInterval(900))
        #expect(timer.mode == .countdown(remaining: 900))
    }
}

struct PendingSyncQueueTests {
    @Test func coalescesProgressPerItem() {
        let queue = PendingSyncQueue(storageKey: nil)
        queue.enqueue(.progress(itemId: "a", currentTime: 10, duration: 100, isFinished: false))
        queue.enqueue(.progress(itemId: "a", currentTime: 20, duration: 100, isFinished: false))
        queue.enqueue(.progress(itemId: "b", currentTime: 5, duration: 100, isFinished: false))
        #expect(queue.operations.count == 2)
        #expect(queue.pendingPosition(for: "a") == 20)
    }

    @Test func offlineCreateThenDeleteCancelsOut() {
        let queue = PendingSyncQueue(storageKey: nil)
        queue.enqueue(.createBookmark(itemId: "a", time: 30, title: "Hi"))
        queue.enqueue(.updateBookmark(itemId: "a", time: 30, title: "Renamed"))
        #expect(queue.operations == [.createBookmark(itemId: "a", time: 30, title: "Renamed")])
        queue.enqueue(.deleteBookmark(itemId: "a", time: 30))
        #expect(queue.isEmpty)
    }

    @Test func liveSyncClearsQueuedProgress() {
        let queue = PendingSyncQueue(storageKey: nil)
        queue.enqueue(.progress(itemId: "a", currentTime: 10, duration: 100, isFinished: false))
        queue.removeProgress(for: "a")
        #expect(queue.isEmpty)
    }
}
