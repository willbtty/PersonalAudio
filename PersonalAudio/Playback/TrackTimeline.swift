import Foundation

/// Maps between "book time" (seconds from the start of the book, as ABS tracks progress) and a
/// position inside one of the book's audio files.
nonisolated struct TrackTimeline: Sendable, Equatable {
    nonisolated struct Position: Equatable, Sendable {
        var trackIndex: Int
        var offset: Double
    }

    let starts: [Double]
    let durations: [Double]

    init(tracks: [AudioTrack]) {
        var starts: [Double] = []
        var durations: [Double] = []
        var running = 0.0
        for track in tracks {
            // Trust ABS's startOffset when present, otherwise accumulate durations.
            let start = track.startOffset > 0 || starts.isEmpty ? track.startOffset : running
            starts.append(start)
            durations.append(track.duration)
            running = start + track.duration
        }
        self.starts = starts
        self.durations = durations
    }

    var count: Int { starts.count }

    var duration: Double {
        guard let lastStart = starts.last, let lastDuration = durations.last else { return 0 }
        return lastStart + lastDuration
    }

    func position(at time: Double) -> Position {
        guard !starts.isEmpty else { return Position(trackIndex: 0, offset: 0) }
        let clamped = min(max(0, time), duration)
        var index = 0
        for (candidate, start) in starts.enumerated() where start <= clamped {
            index = candidate
        }
        let offset = min(max(0, clamped - starts[index]), durations[index])
        return Position(trackIndex: index, offset: offset)
    }

    func time(trackIndex: Int, offset: Double) -> Double {
        guard starts.indices.contains(trackIndex) else { return 0 }
        return starts[trackIndex] + max(0, offset)
    }
}

nonisolated enum ChapterMath {
    /// Index of the chapter containing `time` (the last chapter whose start is <= time).
    static func index(at time: Double, in chapters: [Chapter]) -> Int? {
        guard !chapters.isEmpty else { return nil }
        var result = 0
        for (index, chapter) in chapters.enumerated() where chapter.start <= time + 0.01 {
            result = index
        }
        return result
    }

    /// Chapters to display: the book's own, or one per audio file when it has none.
    static func effectiveChapters(chapters: [Chapter], tracks: [AudioTrack], duration: Double) -> [Chapter] {
        if !chapters.isEmpty { return chapters }
        guard tracks.count > 1 else {
            return [Chapter(start: 0, end: duration, title: "Full Book")]
        }
        let timeline = TrackTimeline(tracks: tracks)
        return tracks.enumerated().map { index, track in
            let start = timeline.starts[index]
            let title = track.title.map { ($0 as NSString).deletingPathExtension } ?? "Part \(index + 1)"
            return Chapter(start: start, end: start + track.duration, title: title)
        }
    }
}
