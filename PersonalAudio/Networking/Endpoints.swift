import Foundation

nonisolated enum HTTPMethod: String, Sendable {
    case get = "GET"
    case post = "POST"
    case patch = "PATCH"
    case delete = "DELETE"
}

/// A typed description of one Audiobookshelf request. Paths are relative to the server base URL
/// (which may include a reverse-proxy sub-path), so the same endpoint works on every address.
nonisolated struct Endpoint<Response: Decodable & Sendable>: Sendable {
    var method: HTTPMethod = .get
    var path: String
    var query: [URLQueryItem] = []
    var body: Data? = nil
    var headers: [String: String] = [:]
    var requiresAuth = true
    var timeout: TimeInterval = 20

    func makeRequest(baseURL: URL, accessToken: String?) -> URLRequest {
        var url = baseURL.appendingAPIPath(path)
        if !query.isEmpty {
            url = url.appending(queryItems: query)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if requiresAuth, let accessToken {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }
}

nonisolated enum LibrarySort: String, CaseIterable, Identifiable, Sendable {
    case title = "media.metadata.title"
    case author = "media.metadata.authorNameLF"
    case addedAt = "addedAt"
    case duration = "media.duration"
    case publishedYear = "media.metadata.publishedYear"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .title: "Title"
        case .author: "Author"
        case .addedAt: "Recently Added"
        case .duration: "Length"
        case .publishedYear: "Published"
        }
    }

    /// The natural direction for each sort (newest/longest first where that makes sense).
    var defaultDescending: Bool {
        switch self {
        case .addedAt, .duration, .publishedYear: true
        case .title, .author: false
        }
    }
}

nonisolated enum ProgressFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case inProgress = "in-progress"
    case notStarted = "not-started"
    case finished = "finished"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: "All Books"
        case .inProgress: "In Progress"
        case .notStarted: "Not Started"
        case .finished: "Finished"
        }
    }

    var queryValue: String? {
        self == .all ? nil : API.filterValue(group: "progress", value: rawValue)
    }
}

/// All the Audiobookshelf endpoints the app uses.
nonisolated enum API {
    static func json<T: Encodable>(_ value: T) -> Data? {
        try? JSONEncoder().encode(value)
    }

    /// ABS list filters are `group.base64(value)`.
    static func filterValue(group: String, value: String) -> String {
        let encoded = Data(value.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        return "\(group).\(encoded)"
    }

    // MARK: Server & auth

    static func status() -> Endpoint<ServerStatus> {
        Endpoint(path: "status", requiresAuth: false, timeout: 6)
    }

    static func login(username: String, password: String) -> Endpoint<LoginResponse> {
        Endpoint(
            method: .post,
            path: "login",
            body: json(["username": username, "password": password]),
            headers: ["x-return-tokens": "true"],
            requiresAuth: false
        )
    }

    static func refresh(refreshToken: String) -> Endpoint<LoginResponse> {
        Endpoint(
            method: .post,
            path: "auth/refresh",
            headers: ["x-refresh-token": refreshToken],
            requiresAuth: false
        )
    }

    static func logout(refreshToken: String?) -> Endpoint<EmptyResponse> {
        var headers: [String: String] = [:]
        if let refreshToken { headers["x-refresh-token"] = refreshToken }
        return Endpoint(method: .post, path: "logout", headers: headers, timeout: 8)
    }

    static func me() -> Endpoint<ABSUser> {
        Endpoint(path: "api/me")
    }

    // MARK: Libraries & browsing

    static func libraries() -> Endpoint<LibrariesResponse> {
        Endpoint(path: "api/libraries")
    }

    static func personalized(libraryId: String) -> Endpoint<[PersonalizedShelf]> {
        Endpoint(
            path: "api/libraries/\(libraryId)/personalized",
            query: [URLQueryItem(name: "minified", value: "1"), URLQueryItem(name: "limit", value: "15")]
        )
    }

    static func libraryItems(
        libraryId: String,
        page: Int,
        limit: Int = 50,
        sort: String = LibrarySort.title.rawValue,
        descending: Bool = false,
        filter: String? = nil
    ) -> Endpoint<PagedResponse<LibraryItem>> {
        var query = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "sort", value: sort),
            URLQueryItem(name: "desc", value: descending ? "1" : "0"),
            URLQueryItem(name: "minified", value: "1"),
            URLQueryItem(name: "include", value: "progress"),
        ]
        if let filter {
            query.append(URLQueryItem(name: "filter", value: filter))
        }
        return Endpoint(path: "api/libraries/\(libraryId)/items", query: query)
    }

    static func seriesBooks(libraryId: String, seriesId: String) -> Endpoint<PagedResponse<LibraryItem>> {
        libraryItems(
            libraryId: libraryId,
            page: 0,
            limit: 200,
            sort: "sequence",
            filter: filterValue(group: "series", value: seriesId)
        )
    }

    static func series(libraryId: String, page: Int, limit: Int = 50) -> Endpoint<PagedResponse<Series>> {
        Endpoint(
            path: "api/libraries/\(libraryId)/series",
            query: [
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "sort", value: "name"),
                URLQueryItem(name: "minified", value: "1"),
            ]
        )
    }

    static func authors(libraryId: String, page: Int, limit: Int = 100) -> Endpoint<PagedResponse<Author>> {
        Endpoint(
            path: "api/libraries/\(libraryId)/authors",
            query: [
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "sort", value: "name"),
            ]
        )
    }

    static func author(id: String) -> Endpoint<Author> {
        Endpoint(path: "api/authors/\(id)", query: [URLQueryItem(name: "include", value: "items,series")])
    }

    static func collections(libraryId: String) -> Endpoint<PagedResponse<BookCollection>> {
        Endpoint(path: "api/libraries/\(libraryId)/collections", query: [URLQueryItem(name: "minified", value: "1")])
    }

    static func item(id: String) -> Endpoint<LibraryItem> {
        Endpoint(
            path: "api/items/\(id)",
            query: [URLQueryItem(name: "expanded", value: "1"), URLQueryItem(name: "include", value: "progress")]
        )
    }

    static func search(libraryId: String, query text: String) -> Endpoint<SearchResults> {
        Endpoint(
            path: "api/libraries/\(libraryId)/search",
            query: [URLQueryItem(name: "q", value: text), URLQueryItem(name: "limit", value: "12")]
        )
    }

    static func coverPath(itemId: String) -> String { "api/items/\(itemId)/cover" }
    static func authorImagePath(authorId: String) -> String { "api/authors/\(authorId)/image" }

    // MARK: Playback & progress

    static func play(itemId: String, request: PlayRequest) -> Endpoint<PlaybackSession> {
        Endpoint(method: .post, path: "api/items/\(itemId)/play", body: json(request))
    }

    static func syncSession(id: String, payload: SessionSyncPayload) -> Endpoint<EmptyResponse> {
        Endpoint(method: .post, path: "api/session/\(id)/sync", body: json(payload), timeout: 10)
    }

    static func closeSession(id: String, payload: SessionSyncPayload?) -> Endpoint<EmptyResponse> {
        Endpoint(method: .post, path: "api/session/\(id)/close", body: payload.flatMap { json($0) }, timeout: 10)
    }

    static func syncLocalSession(_ session: LocalPlaybackSession) -> Endpoint<EmptyResponse> {
        Endpoint(method: .post, path: "api/session/local", body: json(session), timeout: 15)
    }

    static func progress(itemId: String) -> Endpoint<MediaProgress> {
        Endpoint(path: "api/me/progress/\(itemId)")
    }

    static func updateProgress(itemId: String, payload: ProgressUpdatePayload) -> Endpoint<EmptyResponse> {
        Endpoint(method: .patch, path: "api/me/progress/\(itemId)", body: json(payload))
    }

    static func removeProgress(progressId: String) -> Endpoint<EmptyResponse> {
        Endpoint(method: .delete, path: "api/me/progress/\(progressId)")
    }

    // MARK: Bookmarks

    static func createBookmark(itemId: String, time: Double, title: String) -> Endpoint<EmptyResponse> {
        Endpoint(method: .post, path: "api/me/item/\(itemId)/bookmark", body: json(BookmarkPayload(time: time, title: title)))
    }

    static func updateBookmark(itemId: String, time: Double, title: String) -> Endpoint<EmptyResponse> {
        Endpoint(method: .patch, path: "api/me/item/\(itemId)/bookmark", body: json(BookmarkPayload(time: time, title: title)))
    }

    static func deleteBookmark(itemId: String, time: Double) -> Endpoint<EmptyResponse> {
        Endpoint(method: .delete, path: "api/me/item/\(itemId)/bookmark/\(formatTime(time))")
    }

    static func formatTime(_ time: Double) -> String {
        time.rounded() == time ? String(Int(time)) : String(time)
    }
}
