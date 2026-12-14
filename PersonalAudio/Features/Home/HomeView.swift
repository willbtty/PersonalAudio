import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var shelves: [PersonalizedShelf] = []
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var showingSettings = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    if model.isOffline {
                        OfflineBanner()
                    }
                    if model.isOffline || shelves.isEmpty {
                        downloadedShelf
                    }
                    ForEach(shelves.filter { !$0.isEmpty }) { shelf in
                        ShelfSection(shelf: shelf)
                    }
                    if shelves.isEmpty, !isLoading, !model.isOffline, model.downloads.books.isEmpty {
                        emptyState
                    }
                }
                .padding(.vertical)
            }
            .navigationTitle("Home")
            .toolbar {
                LibraryToolbar(showingSettings: $showingSettings)
            }
            .overlay {
                if isLoading && shelves.isEmpty {
                    ProgressView()
                }
            }
            .refreshable {
                await model.refreshUser()
                await load()
            }
            .task(id: model.selectedLibrary?.id) {
                await load()
            }
            .onChange(of: model.connection.activeAddress) { _, address in
                if address != nil, shelves.isEmpty {
                    Task { await load() }
                }
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
            }
            .withRoutes()
        }
    }

    @ViewBuilder
    private var downloadedShelf: some View {
        let books = model.downloads.sortedBooks
        if !books.isEmpty {
            ShelfSection(shelf: PersonalizedShelf(
                id: "downloaded",
                label: "Downloaded",
                type: "book",
                content: .books(books.map(\.item))
            ))
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Nothing Here Yet", systemImage: "books.vertical")
        } description: {
            Text(loadError ?? "Books you add to Audiobookshelf will show up here.")
        } actions: {
            Button("Try Again") {
                Task { await load() }
            }
            .buttonStyle(.bordered)
        }
        .padding(.top, 60)
    }

    private func load() async {
        guard let library = model.selectedLibrary else { return }
        let cacheKey = "shelves-\(library.id)"
        if shelves.isEmpty, let cached = DiskCache.load([CachedShelf].self, key: cacheKey) {
            shelves = cached.map(\.shelf)
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let fresh = try await model.client.send(API.personalized(libraryId: library.id))
            withAnimation {
                shelves = fresh
            }
            loadError = nil
            DiskCache.save(fresh.compactMap(CachedShelf.init), key: cacheKey)
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// Codable wrapper so the home screen can be shown instantly (and offline) from cache.
private nonisolated struct CachedShelf: Codable, Sendable {
    var id: String
    var label: String
    var type: String
    var books: [LibraryItem]?
    var series: [Series]?
    var authors: [Author]?

    init?(_ shelf: PersonalizedShelf) {
        id = shelf.id
        label = shelf.label
        type = shelf.type
        switch shelf.content {
        case .books(let items): books = items
        case .series(let series): self.series = series
        case .authors(let authors): self.authors = authors
        case .unsupported: return nil
        }
    }

    var shelf: PersonalizedShelf {
        let content: PersonalizedShelf.Content
        if let books {
            content = .books(books)
        } else if let series {
            content = .series(series)
        } else if let authors {
            content = .authors(authors)
        } else {
            content = .unsupported
        }
        return PersonalizedShelf(id: id, label: label, type: type, content: content)
    }
}

/// One horizontally scrolling shelf.
struct ShelfSection: View {
    let shelf: PersonalizedShelf

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(shelf.label)
                .font(.title3.weight(.bold))
                .padding(.horizontal)
                .accessibilityAddTraits(.isHeader)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    switch shelf.content {
                    case .books(let items):
                        if shelf.id == "continue-listening" {
                            ForEach(items) { item in
                                NavigationLink(value: Route.item(item)) {
                                    ContinueListeningCard(item: item)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("shelf.\(shelf.id).\(item.id)")
                            }
                        } else {
                            ForEach(items) { item in
                                NavigationLink(value: Route.item(item)) {
                                    BookTile(item: item)
                                        .frame(width: 130)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("shelf.\(shelf.id).\(item.id)")
                            }
                        }
                    case .series(let series):
                        ForEach(series) { entry in
                            NavigationLink(value: Route.series(SeriesRef(id: entry.id, name: entry.name))) {
                                SeriesTile(series: entry)
                                    .frame(width: 150)
                            }
                            .buttonStyle(.plain)
                        }
                    case .authors(let authors):
                        ForEach(authors) { author in
                            NavigationLink(value: Route.author(AuthorRef(id: author.id, name: author.name))) {
                                AuthorTile(author: author)
                                    .frame(width: 100)
                            }
                            .buttonStyle(.plain)
                        }
                    case .unsupported:
                        EmptyView()
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal)
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

/// Large card for "Continue Listening": cover, progress and time left, with a play button.
struct ContinueListeningCard: View {
    let item: LibraryItem
    @Environment(AppModel.self) private var model

    var body: some View {
        let progress = model.mediaProgress(for: item.id)
        let remaining = max(0, item.duration - (progress?.currentTime ?? 0))
        VStack(alignment: .leading, spacing: 8) {
            CoverImage(itemId: item.id, width: 500, cornerRadius: 12)
                .frame(width: 210, height: 210)
                .overlay(alignment: .bottomTrailing) {
                    Button {
                        Task { await model.player.play(item) }
                    } label: {
                        Image(systemName: isCurrentAndPlaying ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .padding(10)
                    .accessibilityLabel("Play \(item.title)")
                }
                .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                ProgressView(value: progress?.fraction ?? 0)
                Text(TimeFormat.remaining(remaining))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 210, alignment: .leading)
        }
    }

    private var isCurrentAndPlaying: Bool {
        model.player.item?.id == item.id && model.player.isPlaying
    }
}

struct SeriesTile: View {
    let series: Series

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                let books = Array((series.books ?? []).prefix(3))
                ForEach(Array(books.enumerated().reversed()), id: \.element.id) { index, book in
                    CoverImage(itemId: book.id, width: 300)
                        .scaleEffect(1 - CGFloat(index) * 0.08)
                        .offset(x: CGFloat(index) * 10, y: -CGFloat(index) * 6)
                        .shadow(color: .black.opacity(0.15), radius: 3, y: 2)
                }
                if books.isEmpty {
                    CoverImage(itemId: series.id, width: 300)
                }
            }
            .padding(.trailing, 16)
            .padding(.top, 10)
            Text(series.name)
                .font(.footnote.weight(.medium))
                .lineLimit(1)
            if let count = series.books?.count {
                Text("\(count) \(count == 1 ? "book" : "books")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct AuthorTile: View {
    let author: Author

    var body: some View {
        VStack(spacing: 6) {
            AuthorImage(authorId: author.id, hasImage: author.imagePath != nil)
            Text(author.name)
                .font(.footnote.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
    }
}
