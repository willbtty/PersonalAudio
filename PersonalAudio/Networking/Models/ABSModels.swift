import Foundation

// Codable mirrors of the Audiobookshelf JSON API (server v2.x). Almost everything is optional
// because ABS returns "minified" and "expanded" variants of the same objects, and older
// servers omit newer keys.

// MARK: - Server & auth

nonisolated struct ServerStatus: Decodable, Sendable {
    var app: String?
    var serverVersion: String?
    var isInit: Bool?
    var authMethods: [String]?
}

nonisolated struct ABSUser: Codable, Hashable, Sendable {
    var id: String
    var username: String
    var type: String?
    /// Legacy, non-expiring API token (servers before 2.26, still sent by newer ones).
    var token: String?
    /// JWT access token (servers 2.26+).
    var accessToken: String?
    /// JWT refresh token, only present when the request sent `x-return-tokens: true`.
    var refreshToken: String?
    var mediaProgress: [MediaProgress]?
    var bookmarks: [Bookmark]?
}

nonisolated struct ServerSettings: Decodable, Sendable {
    var version: String?
}

nonisolated struct LoginResponse: Decodable, Sendable {
    var user: ABSUser
    var userDefaultLibraryId: String?
    var serverSettings: ServerSettings?
}

// MARK: - Libraries

nonisolated struct Library: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var mediaType: String?
    var displayOrder: Int?
    var icon: String?

    var isBookLibrary: Bool { (mediaType ?? "book") == "book" }
}

nonisolated struct LibrariesResponse: Decodable, Sendable {
    var libraries: [Library]
}

nonisolated struct PagedResponse<Element: Decodable & Sendable>: Decodable, Sendable {
    var results: [Element]
    var total: Int?
    var limit: Int?
    var page: Int?
}

// MARK: - Library items

nonisolated struct LibraryItem: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var libraryId: String?
    var mediaType: String?
    var addedAt: Double?
    var updatedAt: Double?
    var isMissing: Bool?
    var isInvalid: Bool?
    var media: BookMedia
    /// Present on `GET /api/items/:id?include=progress`.
    var userMediaProgress: MediaProgress?
    var progressLastUpdate: Double?

    var title: String { media.metadata.title ?? "Untitled" }
    var subtitle: String? { media.metadata.subtitle }
    var authorLine: String { media.metadata.authorLine }
    var narratorLine: String? { media.metadata.narratorLine }
    var duration: Double { media.duration ?? 0 }
}

nonisolated struct BookMedia: Codable, Hashable, Sendable {
    var id: String?
    var metadata: BookMetadata
    var coverPath: String?
    var tags: [String]?
    var numTracks: Int?
    var numChapters: Int?
    var duration: Double?
    var size: Double?
    var chapters: [Chapter]?
    var tracks: [AudioTrack]?
    var ebookFormat: String?

    init(id: String? = nil, metadata: BookMetadata, coverPath: String? = nil, tags: [String]? = nil,
         numTracks: Int? = nil, numChapters: Int? = nil, duration: Double? = nil, size: Double? = nil,
         chapters: [Chapter]? = nil, tracks: [AudioTrack]? = nil, ebookFormat: String? = nil) {
        self.id = id
        self.metadata = metadata
        self.coverPath = coverPath
        self.tags = tags
        self.numTracks = numTracks
        self.numChapters = numChapters
        self.duration = duration
        self.size = size
        self.chapters = chapters
        self.tracks = tracks
        self.ebookFormat = ebookFormat
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try? c.decodeIfPresent(String.self, forKey: .id)
        metadata = (try? c.decodeIfPresent(BookMetadata.self, forKey: .metadata)) ?? BookMetadata()
        coverPath = try? c.decodeIfPresent(String.self, forKey: .coverPath)
        tags = try? c.decodeIfPresent([String].self, forKey: .tags)
        numTracks = try? c.decodeIfPresent(Int.self, forKey: .numTracks)
        numChapters = try? c.decodeIfPresent(Int.self, forKey: .numChapters)
        duration = try? c.decodeIfPresent(Double.self, forKey: .duration)
        size = try? c.decodeIfPresent(Double.self, forKey: .size)
        chapters = try? c.decodeIfPresent([Chapter].self, forKey: .chapters)
        tracks = try? c.decodeIfPresent([AudioTrack].self, forKey: .tracks)
        ebookFormat = try? c.decodeIfPresent(String.self, forKey: .ebookFormat)
    }
}

nonisolated struct AuthorRef: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
}

nonisolated struct SeriesRef: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var sequence: String?

    init(id: String, name: String, sequence: String? = nil) {
        self.id = id
        self.name = name
        self.sequence = sequence
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        if let text = try? c.decodeIfPresent(String.self, forKey: .sequence) {
            sequence = text
        } else if let number = try? c.decodeIfPresent(Double.self, forKey: .sequence) {
            sequence = number.formatted(.number.precision(.fractionLength(0...2)))
        } else {
            sequence = nil
        }
    }
}

nonisolated struct BookMetadata: Codable, Hashable, Sendable {
    var title: String?
    var subtitle: String?
    var authorName: String?
    var narratorName: String?
    var seriesName: String?
    var authors: [AuthorRef]?
    var narrators: [String]?
    var series: [SeriesRef]?
    var genres: [String]?
    var publishedYear: String?
    var publisher: String?
    var description: String?
    var descriptionPlain: String?
    var language: String?
    var isbn: String?
    var asin: String?
    var explicit: Bool?
    var abridged: Bool?

    init(title: String? = nil, subtitle: String? = nil, authorName: String? = nil, narratorName: String? = nil,
         seriesName: String? = nil, authors: [AuthorRef]? = nil, narrators: [String]? = nil,
         series: [SeriesRef]? = nil, genres: [String]? = nil, publishedYear: String? = nil,
         publisher: String? = nil, description: String? = nil, descriptionPlain: String? = nil,
         language: String? = nil, isbn: String? = nil, asin: String? = nil, explicit: Bool? = nil,
         abridged: Bool? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.authorName = authorName
        self.narratorName = narratorName
        self.seriesName = seriesName
        self.authors = authors
        self.narrators = narrators
        self.series = series
        self.genres = genres
        self.publishedYear = publishedYear
        self.publisher = publisher
        self.description = description
        self.descriptionPlain = descriptionPlain
        self.language = language
        self.isbn = isbn
        self.asin = asin
        self.explicit = explicit
        self.abridged = abridged
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        subtitle = try? c.decodeIfPresent(String.self, forKey: .subtitle)
        authorName = try? c.decodeIfPresent(String.self, forKey: .authorName)
        narratorName = try? c.decodeIfPresent(String.self, forKey: .narratorName)
        seriesName = try? c.decodeIfPresent(String.self, forKey: .seriesName)
        authors = try? c.decodeIfPresent([AuthorRef].self, forKey: .authors)
        narrators = try? c.decodeIfPresent([String].self, forKey: .narrators)
        // `series` is an array on expanded items but a single object on items returned by a
        // series filter or an author's series grouping.
        if let list = try? c.decodeIfPresent([SeriesRef].self, forKey: .series) {
            series = list
        } else if let single = try? c.decodeIfPresent(SeriesRef.self, forKey: .series) {
            series = [single]
        } else {
            series = nil
        }
        genres = try? c.decodeIfPresent([String].self, forKey: .genres)
        if let year = try? c.decodeIfPresent(String.self, forKey: .publishedYear) {
            publishedYear = year
        } else if let year = try? c.decodeIfPresent(Int.self, forKey: .publishedYear) {
            publishedYear = String(year)
        } else {
            publishedYear = nil
        }
        publisher = try? c.decodeIfPresent(String.self, forKey: .publisher)
        description = try? c.decodeIfPresent(String.self, forKey: .description)
        descriptionPlain = try? c.decodeIfPresent(String.self, forKey: .descriptionPlain)
        language = try? c.decodeIfPresent(String.self, forKey: .language)
        isbn = try? c.decodeIfPresent(String.self, forKey: .isbn)
        asin = try? c.decodeIfPresent(String.self, forKey: .asin)
        explicit = try? c.decodeIfPresent(Bool.self, forKey: .explicit)
        abridged = try? c.decodeIfPresent(Bool.self, forKey: .abridged)
    }

    var authorLine: String {
        if let authorName, !authorName.isEmpty { return authorName }
        if let authors, !authors.isEmpty { return authors.map(\.name).joined(separator: ", ") }
        return "Unknown author"
    }

    var narratorLine: String? {
        if let narratorName, !narratorName.isEmpty { return narratorName }
        if let narrators, !narrators.isEmpty { return narrators.joined(separator: ", ") }
        return nil
    }

    /// Plain-text description; ABS descriptions are often HTML.
    var plainDescription: String? {
        if let descriptionPlain, !descriptionPlain.isEmpty { return descriptionPlain }
        guard let description, !description.isEmpty else { return nil }
        return description.strippingHTML()
    }
}

nonisolated struct Chapter: Codable, Hashable, Sendable, Identifiable {
    var start: Double
    var end: Double
    var title: String

    var id: Double { start }
    var duration: Double { max(0, end - start) }

    init(start: Double, end: Double, title: String) {
        self.start = start
        self.end = end
        self.title = title
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = (try? c.decode(Double.self, forKey: .start)) ?? 0
        end = (try? c.decode(Double.self, forKey: .end)) ?? start
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
    }
}

nonisolated struct AudioFileMetadata: Codable, Hashable, Sendable {
    var filename: String?
    var ext: String?
    var size: Double?
}

nonisolated struct AudioTrack: Codable, Hashable, Sendable {
    var index: Int?
    var startOffset: Double
    var duration: Double
    var title: String?
    var contentUrl: String?
    var mimeType: String?
    var ino: String?
    var metadata: AudioFileMetadata?

    init(index: Int?, startOffset: Double, duration: Double, title: String? = nil, contentUrl: String? = nil,
         mimeType: String? = nil, ino: String? = nil, metadata: AudioFileMetadata? = nil) {
        self.index = index
        self.startOffset = startOffset
        self.duration = duration
        self.title = title
        self.contentUrl = contentUrl
        self.mimeType = mimeType
        self.ino = ino
        self.metadata = metadata
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try? c.decodeIfPresent(Int.self, forKey: .index)
        startOffset = (try? c.decodeIfPresent(Double.self, forKey: .startOffset)) ?? 0
        duration = (try? c.decodeIfPresent(Double.self, forKey: .duration)) ?? 0
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        contentUrl = try? c.decodeIfPresent(String.self, forKey: .contentUrl)
        mimeType = try? c.decodeIfPresent(String.self, forKey: .mimeType)
        ino = try? c.decodeIfPresent(String.self, forKey: .ino)
        metadata = try? c.decodeIfPresent(AudioFileMetadata.self, forKey: .metadata)
    }

    var fileExtension: String {
        if let ext = metadata?.ext, !ext.isEmpty {
            return ext.hasPrefix(".") ? String(ext.dropFirst()) : ext
        }
        if let filename = metadata?.filename, let dot = filename.lastIndex(of: ".") {
            return String(filename[filename.index(after: dot)...])
        }
        return "mp3"
    }
}

// MARK: - Progress & bookmarks

nonisolated struct MediaProgress: Codable, Hashable, Sendable {
    var id: String?
    var libraryItemId: String
    var episodeId: String?
    var duration: Double?
    var progress: Double?
    var currentTime: Double?
    var isFinished: Bool?
    var hideFromContinueListening: Bool?
    var lastUpdate: Double?
    var startedAt: Double?
    var finishedAt: Double?

    var fraction: Double {
        if isFinished == true { return 1 }
        if let progress { return min(max(progress, 0), 1) }
        if let currentTime, let duration, duration > 0 { return min(max(currentTime / duration, 0), 1) }
        return 0
    }
}

nonisolated struct Bookmark: Codable, Hashable, Sendable, Identifiable {
    var libraryItemId: String
    var title: String
    var time: Double
    var createdAt: Double?

    var id: String { "\(libraryItemId)-\(time)" }
}

// MARK: - Series, authors, collections

nonisolated struct Series: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var description: String?
    var addedAt: Double?
    var books: [LibraryItem]?
}

nonisolated struct AuthorSeriesGroup: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var items: [LibraryItem]
}

nonisolated struct Author: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var description: String?
    var imagePath: String?
    var numBooks: Int?
    var libraryItems: [LibraryItem]?
    var series: [AuthorSeriesGroup]?
}

nonisolated struct AuthorsResponse: Decodable, Sendable {
    var authors: [Author]
}

nonisolated struct BookCollection: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var description: String?
    var books: [LibraryItem]?
}

// MARK: - Home shelves

nonisolated struct PersonalizedShelf: Decodable, Sendable, Identifiable {
    nonisolated enum Content: Sendable {
        case books([LibraryItem])
        case series([Series])
        case authors([Author])
        case unsupported
    }

    var id: String
    var label: String
    var type: String
    var total: Int?
    var content: Content

    private nonisolated enum CodingKeys: String, CodingKey {
        case id, label, type, total, entities
    }

    init(id: String, label: String, type: String, total: Int? = nil, content: Content) {
        self.id = id
        self.label = label
        self.type = type
        self.total = total
        self.content = content
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? id
        type = (try? c.decodeIfPresent(String.self, forKey: .type)) ?? ""
        total = try? c.decodeIfPresent(Int.self, forKey: .total)
        switch type {
        case "book":
            content = .books((try? c.decode(LossyArray<LibraryItem>.self, forKey: .entities).elements) ?? [])
        case "series":
            content = .series((try? c.decode(LossyArray<Series>.self, forKey: .entities).elements) ?? [])
        case "authors":
            content = .authors((try? c.decode(LossyArray<Author>.self, forKey: .entities).elements) ?? [])
        default:
            content = .unsupported
        }
    }

    var isEmpty: Bool {
        switch content {
        case .books(let items): items.isEmpty
        case .series(let series): series.isEmpty
        case .authors(let authors): authors.isEmpty
        case .unsupported: true
        }
    }
}

/// Decodes an array while skipping elements that fail to decode, so one odd item never
/// blanks a whole shelf.
nonisolated struct LossyArray<Element: Decodable & Sendable>: Decodable, Sendable {
    var elements: [Element]

    private nonisolated struct Skip: Decodable {}

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var result: [Element] = []
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                result.append(element)
            } else {
                _ = try? container.decode(Skip.self)
            }
        }
        elements = result
    }
}

// MARK: - Search

nonisolated struct SearchResults: Decodable, Sendable {
    nonisolated struct BookMatch: Decodable, Sendable {
        var libraryItem: LibraryItem
    }

    nonisolated struct SeriesMatch: Decodable, Sendable {
        var series: Series
        var books: [LibraryItem]?
    }

    nonisolated struct NarratorMatch: Decodable, Sendable, Hashable {
        var name: String
        var numBooks: Int?
    }

    var book: [BookMatch]?
    var series: [SeriesMatch]?
    var authors: [Author]?
    var narrators: [NarratorMatch]?

    var isEmpty: Bool {
        (book ?? []).isEmpty && (series ?? []).isEmpty && (authors ?? []).isEmpty && (narrators ?? []).isEmpty
    }
}

// MARK: - Playback

nonisolated enum PlayMethod: Int, Codable, Sendable {
    case directPlay = 0
    case directStream = 1
    case transcode = 2
    case local = 3
}

nonisolated struct DeviceInfoPayload: Codable, Hashable, Sendable {
    var deviceId: String
    var clientName: String
    var clientVersion: String
    var manufacturer: String
    var model: String
    var osName: String?
    var osVersion: String?
}

nonisolated struct PlayRequest: Encodable, Sendable {
    var deviceInfo: DeviceInfoPayload
    var forceDirectPlay: Bool
    var forceTranscode: Bool
    var supportedMimeTypes: [String]
    var mediaPlayer: String
}

nonisolated struct PlaybackSession: Codable, Sendable, Identifiable {
    var id: String
    var libraryItemId: String
    var displayTitle: String?
    var displayAuthor: String?
    var coverPath: String?
    var duration: Double
    var currentTime: Double
    var playMethod: Int?
    var audioTracks: [AudioTrack]
    var chapters: [Chapter]
    var libraryItem: LibraryItem?

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        libraryItemId = try c.decode(String.self, forKey: .libraryItemId)
        displayTitle = try? c.decodeIfPresent(String.self, forKey: .displayTitle)
        displayAuthor = try? c.decodeIfPresent(String.self, forKey: .displayAuthor)
        coverPath = try? c.decodeIfPresent(String.self, forKey: .coverPath)
        duration = (try? c.decodeIfPresent(Double.self, forKey: .duration)) ?? 0
        currentTime = (try? c.decodeIfPresent(Double.self, forKey: .currentTime)) ?? 0
        playMethod = try? c.decodeIfPresent(Int.self, forKey: .playMethod)
        audioTracks = (try? c.decodeIfPresent([AudioTrack].self, forKey: .audioTracks)) ?? []
        chapters = (try? c.decodeIfPresent([Chapter].self, forKey: .chapters)) ?? []
        libraryItem = try? c.decodeIfPresent(LibraryItem.self, forKey: .libraryItem)
    }

    var isTranscode: Bool { playMethod == PlayMethod.transcode.rawValue }
}

nonisolated struct SessionSyncPayload: Codable, Sendable {
    var currentTime: Double
    var timeListened: Double
    var duration: Double
}

nonisolated struct ProgressUpdatePayload: Codable, Sendable {
    var currentTime: Double?
    var duration: Double?
    var progress: Double?
    var isFinished: Bool?
}

nonisolated struct BookmarkPayload: Codable, Sendable {
    var time: Double
    var title: String
}

/// A listening session recorded on-device (downloaded/offline playback), uploaded through
/// `POST /api/session/local`.
nonisolated struct LocalPlaybackSession: Codable, Sendable, Identifiable, Hashable {
    var id: String
    var userId: String?
    var libraryId: String?
    var libraryItemId: String
    var mediaType: String
    var displayTitle: String?
    var displayAuthor: String?
    var duration: Double
    var playMethod: Int
    var mediaPlayer: String
    var deviceInfo: DeviceInfoPayload?
    var startTime: Double
    var currentTime: Double
    var timeListening: Double
    var startedAt: Double
    var updatedAt: Double
    var date: String
    var dayOfWeek: String
}

// MARK: - Helpers

nonisolated struct EmptyResponse: Decodable, Sendable {
    init() {}
    init(from decoder: any Decoder) throws {}
}

nonisolated extension String {
    func strippingHTML() -> String {
        var text = self
        for tag in ["<br>", "<br/>", "<br />", "</p>", "</div>", "</li>"] {
            text = text.replacingOccurrences(of: tag, with: "\n", options: .caseInsensitive)
        }
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&amp;": "&", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " "]
        for (entity, value) in entities {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        while text.contains("\n\n\n") {
            text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
