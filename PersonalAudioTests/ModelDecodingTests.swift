import Foundation
import Testing
@testable import PersonalAudio

/// JSON shapes taken from the Audiobookshelf server serializers (v2.39).
struct ModelDecodingTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    @Test func decodesJWTLoginResponse() throws {
        let json = #"""
        {"user":{"id":"u1","username":"will","type":"admin","token":"legacy","accessToken":"jwt-access","refreshToken":"jwt-refresh",
          "mediaProgress":[{"id":"p1","libraryItemId":"li_1","duration":3600,"progress":0.5,"currentTime":1800,"isFinished":false,"lastUpdate":1700000000000}],
          "bookmarks":[{"libraryItemId":"li_1","title":"Great line","time":120,"createdAt":1700000000000}]},
         "userDefaultLibraryId":"lib_1","serverSettings":{"version":"2.39.0"},"Source":"docker"}
        """#
        let response = try decode(LoginResponse.self, json)
        let tokens = try #require(AuthTokens(user: response.user))
        #expect(tokens.accessToken == "jwt-access")
        #expect(tokens.refreshToken == "jwt-refresh")
        #expect(response.user.mediaProgress?.first?.fraction == 0.5)
        #expect(response.user.bookmarks?.first?.title == "Great line")
    }

    @Test func decodesExpandedItemWithSeriesArrayAndTracks() throws {
        let json = #"""
        {"id":"li_1","libraryId":"lib_1","mediaType":"book","addedAt":1650621073750,
         "media":{"id":"b1","libraryItemId":"li_1","coverPath":"/metadata/items/li_1/cover.jpg","duration":7200.5,"size":123456789,
           "metadata":{"title":"The Book","subtitle":null,"authors":[{"id":"a1","name":"Jane Doe"}],"narrators":["John Roe"],
             "series":[{"id":"s1","name":"Saga","sequence":"2"}],"genres":["Fantasy"],"publishedYear":"2020",
             "description":"<p>Hello &amp; welcome</p>","authorName":"Jane Doe","narratorName":"John Roe","seriesName":"Saga #2"},
           "chapters":[{"id":0,"start":0,"end":3600,"title":"Chapter 1"},{"id":1,"start":3600,"end":7200.5,"title":"Chapter 2"}],
           "tracks":[{"index":1,"ino":"111","startOffset":0,"duration":3600,"title":"part1.mp3","contentUrl":"/api/items/li_1/file/111","mimeType":"audio/mpeg","metadata":{"filename":"part1.mp3","ext":".mp3","size":1000}},
                     {"index":2,"ino":"222","startOffset":3600,"duration":3600.5,"title":"part2.mp3","contentUrl":"/api/items/li_1/file/222","mimeType":"audio/mpeg","metadata":{"filename":"part2.mp3","ext":".mp3","size":1000}}]},
         "userMediaProgress":{"libraryItemId":"li_1","currentTime":100,"duration":7200.5,"progress":0.01,"isFinished":false}}
        """#
        let item = try decode(LibraryItem.self, json)
        #expect(item.title == "The Book")
        #expect(item.authorLine == "Jane Doe")
        #expect(item.media.metadata.series?.first?.sequence == "2")
        #expect(item.media.chapters?.count == 2)
        #expect(item.media.tracks?.last?.startOffset == 3600)
        #expect(item.media.tracks?.first?.fileExtension == "mp3")
        #expect(item.media.metadata.plainDescription == "Hello & welcome")
        #expect(item.userMediaProgress?.currentTime == 100)
    }

    @Test func decodesMinifiedItemWithSingleSeriesObject() throws {
        let json = #"""
        {"id":"li_2","media":{"metadata":{"title":"Book Two","authorName":"A. Writer","series":{"id":"s1","name":"Saga","sequence":null},"publishedYear":1999},"duration":100,"numChapters":3}}
        """#
        let item = try decode(LibraryItem.self, json)
        #expect(item.media.metadata.series?.first?.id == "s1")
        #expect(item.media.metadata.series?.first?.sequence == nil)
        #expect(item.media.metadata.publishedYear == "1999")
    }

    @Test func decodesPersonalizedShelvesAndSkipsUnknownTypes() throws {
        let json = #"""
        [{"id":"continue-listening","label":"Continue Listening","type":"book","entities":[{"id":"li_1","media":{"metadata":{"title":"A"}}}],"total":1},
         {"id":"recent-series","label":"Recent Series","type":"series","entities":[{"id":"s1","name":"Saga","books":[{"id":"li_1","media":{"metadata":{"title":"A"}}}]}]},
         {"id":"newest-authors","label":"Newest Authors","type":"authors","entities":[{"id":"a1","name":"Jane","numBooks":3}]},
         {"id":"newest-episodes","label":"Newest Episodes","type":"episode","entities":[{"weird":true}]}]
        """#
        let shelves = try decode([PersonalizedShelf].self, json)
        #expect(shelves.count == 4)
        if case .books(let items) = shelves[0].content { #expect(items.first?.id == "li_1") } else { Issue.record("expected books") }
        if case .series(let series) = shelves[1].content { #expect(series.first?.books?.count == 1) } else { Issue.record("expected series") }
        if case .authors(let authors) = shelves[2].content { #expect(authors.first?.numBooks == 3) } else { Issue.record("expected authors") }
        if case .unsupported = shelves[3].content {} else { Issue.record("expected unsupported") }
    }

    @Test func decodesPlaybackSession() throws {
        let json = #"""
        {"id":"play_1","userId":"u1","libraryId":"lib_1","libraryItemId":"li_1","mediaType":"book","displayTitle":"The Book","displayAuthor":"Jane Doe",
         "duration":7200.5,"playMethod":0,"currentTime":42.5,"startTime":42.5,"timeListening":0,
         "chapters":[{"id":0,"start":0,"end":3600,"title":"Chapter 1"}],
         "audioTracks":[{"index":1,"startOffset":0,"duration":3600,"title":"part1.mp3","contentUrl":"/api/items/li_1/file/111","mimeType":"audio/mpeg","codec":"mp3","metadata":{"filename":"part1.mp3","ext":".mp3"}}],
         "libraryItem":{"id":"li_1","media":{"metadata":{"title":"The Book"}}}}
        """#
        let session = try decode(PlaybackSession.self, json)
        #expect(session.id == "play_1")
        #expect(session.currentTime == 42.5)
        #expect(session.audioTracks.count == 1)
        #expect(session.isTranscode == false)
        #expect(session.libraryItem?.title == "The Book")
    }

    @Test func decodesSearchResults() throws {
        let json = #"""
        {"book":[{"libraryItem":{"id":"li_1","media":{"metadata":{"title":"A"}}},"matchKey":"title","matchText":"A"}],
         "narrators":[{"name":"John Roe","numBooks":2}],"tags":[],"genres":[],
         "series":[{"series":{"id":"s1","name":"Saga"},"books":[]}],
         "authors":[{"id":"a1","name":"Jane","numBooks":3}]}
        """#
        let results = try decode(SearchResults.self, json)
        #expect(results.book?.count == 1)
        #expect(results.series?.first?.series.name == "Saga")
        #expect(results.narrators?.first?.name == "John Roe")
        #expect(results.isEmpty == false)
    }
}
