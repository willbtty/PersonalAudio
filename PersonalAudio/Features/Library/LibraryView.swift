import SwiftUI

/// Library tab: category rows (like Music's Library) above a "Recently Added" grid.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var recent: [LibraryItem] = []
    @State private var showingSettings = false

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 16)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if model.isOffline {
                        OfflineBanner()
                    }
                    VStack(spacing: 0) {
                        CategoryRow(title: "Books", systemImage: "book", route: .allBooks)
                        Divider().padding(.leading, 56)
                        CategoryRow(title: "Series", systemImage: "square.stack", route: .allSeries)
                        Divider().padding(.leading, 56)
                        CategoryRow(title: "Authors", systemImage: "person.2", route: .allAuthors)
                        Divider().padding(.leading, 56)
                        CategoryRow(title: "Collections", systemImage: "rectangle.stack", route: .allCollections)
                    }
                    .padding(.horizontal)

                    if !recent.isEmpty {
                        Text("Recently Added")
                            .font(.title3.weight(.bold))
                            .padding(.horizontal)
                            .accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: columns, spacing: 20) {
                            ForEach(recent) { item in
                                NavigationLink(value: Route.item(item)) {
                                    BookTile(item: item)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
                .padding(.vertical)
            }
            .navigationTitle(model.selectedLibrary?.name ?? "Library")
            .toolbar {
                LibraryToolbar(showingSettings: $showingSettings)
            }
            .refreshable { await loadRecent() }
            .task(id: model.selectedLibrary?.id) { await loadRecent() }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
            }
            .withRoutes()
        }
    }

    private func loadRecent() async {
        guard let library = model.selectedLibrary else { return }
        let endpoint = API.libraryItems(libraryId: library.id, page: 0, limit: 24, sort: LibrarySort.addedAt.rawValue, descending: true)
        if let response = try? await model.client.send(endpoint) {
            recent = response.results
        }
    }
}

private struct CategoryRow: View {
    let title: String
    let systemImage: String
    let route: Route

    var body: some View {
        NavigationLink(value: route) {
            HStack(spacing: 16) {
                Image(systemName: systemImage)
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 28)
                Text(title)
                    .font(.title3)
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Books

struct BooksGridView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("library.sort") private var sort: LibrarySort = .title
    @AppStorage("library.descending") private var descending = false
    @AppStorage("library.filter") private var filter: ProgressFilter = .all
    @AppStorage("library.layout.list") private var showsList = false
    @State private var items: [LibraryItem] = []
    @State private var total: Int?
    @State private var page = 0
    @State private var isLoading = false
    @State private var errorMessage: String?

    private let columns = [GridItem(.adaptive(minimum: 105), spacing: 16)]

    var body: some View {
        Group {
            if model.isOffline {
                offlineList
            } else if showsList {
                List {
                    ForEach(items) { item in
                        NavigationLink(value: Route.item(item)) {
                            BookRow(item: item)
                        }
                        .onAppear { loadMoreIfNeeded(after: item) }
                    }
                }
                .listStyle(.plain)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(items) { item in
                            NavigationLink(value: Route.item(item)) {
                                BookTile(item: item)
                            }
                            .buttonStyle(.plain)
                            .onAppear { loadMoreIfNeeded(after: item) }
                        }
                    }
                    .padding()
                    if isLoading && !items.isEmpty {
                        ProgressView().padding()
                    }
                }
            }
        }
        .overlay {
            if isLoading && items.isEmpty {
                ProgressView()
            } else if !isLoading && items.isEmpty && !model.isOffline {
                ContentUnavailableView(
                    filter == .all ? "No Books" : "No \(filter.label) Books",
                    systemImage: "book",
                    description: Text(errorMessage ?? "")
                )
            }
        }
        .navigationTitle(filter == .all ? "Books" : filter.label)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort By", selection: $sort) {
                        ForEach(LibrarySort.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    Toggle("Descending", isOn: $descending)
                    Divider()
                    Picker("Show", selection: $filter) {
                        ForEach(ProgressFilter.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    Divider()
                    Picker("Layout", selection: $showsList) {
                        Label("Grid", systemImage: "square.grid.2x2").tag(false)
                        Label("List", systemImage: "list.bullet").tag(true)
                    }
                } label: {
                    Label("Sort and Filter", systemImage: "line.3.horizontal.decrease")
                }
            }
        }
        .task(id: QueryKey(libraryId: model.selectedLibrary?.id, sort: sort, descending: descending, filter: filter)) {
            await reload()
        }
        .onChange(of: sort) { _, newSort in
            descending = newSort.defaultDescending
        }
        .refreshable { await reload() }
    }

    private var offlineList: some View {
        List(model.downloads.sortedBooks) { book in
            NavigationLink(value: Route.item(book.item)) {
                BookRow(item: book.item)
            }
        }
        .listStyle(.plain)
        .overlay {
            if model.downloads.books.isEmpty {
                ContentUnavailableView("Offline", systemImage: "wifi.slash", description: Text("Download books to listen without a connection."))
            }
        }
    }

    private struct QueryKey: Equatable {
        var libraryId: String?
        var sort: LibrarySort
        var descending: Bool
        var filter: ProgressFilter
    }

    private func reload() async {
        page = 0
        total = nil
        items = []
        await loadPage()
    }

    private func loadMoreIfNeeded(after item: LibraryItem) {
        guard item.id == items.last?.id, !isLoading else { return }
        if let total, items.count >= total { return }
        Task { await loadPage() }
    }

    private func loadPage() async {
        guard let library = model.selectedLibrary, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let endpoint = API.libraryItems(
            libraryId: library.id,
            page: page,
            sort: sort.rawValue,
            descending: descending,
            filter: filter.queryValue
        )
        do {
            let response = try await model.client.send(endpoint)
            let known = Set(items.map(\.id))
            items.append(contentsOf: response.results.filter { !known.contains($0.id) })
            total = response.total
            page += 1
            errorMessage = nil
            if response.results.isEmpty { total = items.count }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

// MARK: - Series

struct SeriesListView: View {
    @Environment(AppModel.self) private var model
    @State private var series: [Series] = []
    @State private var total: Int?
    @State private var page = 0
    @State private var isLoading = false

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 20)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 24) {
                ForEach(series) { entry in
                    NavigationLink(value: Route.series(SeriesRef(id: entry.id, name: entry.name))) {
                        SeriesTile(series: entry)
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if entry.id == series.last?.id { Task { await loadPage() } }
                    }
                }
            }
            .padding()
        }
        .overlay {
            if isLoading && series.isEmpty { ProgressView() }
        }
        .navigationTitle("Series")
        .task(id: model.selectedLibrary?.id) {
            series = []
            page = 0
            total = nil
            await loadPage()
        }
    }

    private func loadPage() async {
        guard let library = model.selectedLibrary, !isLoading else { return }
        if let total, series.count >= total { return }
        isLoading = true
        defer { isLoading = false }
        guard let response = try? await model.client.send(API.series(libraryId: library.id, page: page)) else { return }
        let known = Set(series.map(\.id))
        series.append(contentsOf: response.results.filter { !known.contains($0.id) })
        total = response.results.isEmpty ? series.count : response.total
        page += 1
    }
}

struct SeriesDetailView: View {
    let series: SeriesRef
    @Environment(AppModel.self) private var model
    @State private var books: [LibraryItem] = []
    @State private var isLoading = true

    var body: some View {
        List {
            ForEach(books) { item in
                NavigationLink(value: Route.item(item)) {
                    BookRow(item: item, detail: sequenceLabel(for: item))
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if isLoading && books.isEmpty { ProgressView() }
        }
        .navigationTitle(series.name)
        .toolbar {
            if let next = nextUp {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await model.player.play(next) }
                    } label: {
                        Label("Play Next Unfinished", systemImage: "play.fill")
                    }
                }
            }
        }
        .task {
            guard let library = model.selectedLibrary else { return }
            defer { isLoading = false }
            if let response = try? await model.client.send(API.seriesBooks(libraryId: library.id, seriesId: series.id)) {
                books = response.results
            }
        }
    }

    private var nextUp: LibraryItem? {
        books.first { model.mediaProgress(for: $0.id)?.isFinished != true }
    }

    private func sequenceLabel(for item: LibraryItem) -> String? {
        let match = item.media.metadata.series?.first { $0.id == series.id }
        guard let sequence = match?.sequence, !sequence.isEmpty else { return nil }
        return "Book \(sequence)"
    }
}

// MARK: - Authors

struct AuthorsGridView: View {
    @Environment(AppModel.self) private var model
    @State private var authors: [Author] = []
    @State private var total: Int?
    @State private var page = 0
    @State private var isLoading = false

    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 18)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 22) {
                ForEach(authors) { author in
                    NavigationLink(value: Route.author(AuthorRef(id: author.id, name: author.name))) {
                        VStack(spacing: 6) {
                            AuthorTile(author: author)
                            if let count = author.numBooks {
                                Text("\(count) \(count == 1 ? "book" : "books")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if author.id == authors.last?.id { Task { await loadPage() } }
                    }
                }
            }
            .padding()
        }
        .overlay {
            if isLoading && authors.isEmpty { ProgressView() }
        }
        .navigationTitle("Authors")
        .task(id: model.selectedLibrary?.id) {
            authors = []
            page = 0
            total = nil
            await loadPage()
        }
    }

    private func loadPage() async {
        guard let library = model.selectedLibrary, !isLoading else { return }
        if let total, authors.count >= total { return }
        isLoading = true
        defer { isLoading = false }
        guard let response = try? await model.client.send(API.authors(libraryId: library.id, page: page)) else { return }
        let known = Set(authors.map(\.id))
        authors.append(contentsOf: response.results.filter { !known.contains($0.id) })
        total = response.results.isEmpty ? authors.count : response.total
        page += 1
    }
}

struct AuthorDetailView: View {
    let author: AuthorRef
    @Environment(AppModel.self) private var model
    @State private var details: Author?
    @State private var expanded = false

    private let columns = [GridItem(.adaptive(minimum: 105), spacing: 16)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(spacing: 12) {
                    AuthorImage(authorId: author.id, hasImage: details?.imagePath != nil, width: 500)
                        .frame(width: 140, height: 140)
                        .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
                    Text(author.name)
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)

                if let description = details?.description?.strippingHTML(), !description.isEmpty {
                    ExpandableText(text: description)
                        .padding(.horizontal)
                }

                ForEach(details?.series ?? []) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        NavigationLink(value: Route.series(SeriesRef(id: group.id, name: group.name))) {
                            HStack {
                                Text(group.name).font(.title3.weight(.bold))
                                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal)
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 14) {
                                ForEach(group.items) { item in
                                    NavigationLink(value: Route.item(item)) {
                                        BookTile(item: item).frame(width: 120)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal)
                        }
                        .scrollIndicators(.hidden)
                    }
                }

                if let items = details?.libraryItems, !items.isEmpty {
                    Text("All Books")
                        .font(.title3.weight(.bold))
                        .padding(.horizontal)
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(items) { item in
                            NavigationLink(value: Route.item(item)) {
                                BookTile(item: item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .padding(.vertical)
        }
        .overlay {
            if details == nil { ProgressView() }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task {
            details = try? await model.client.send(API.author(id: author.id))
        }
    }
}

// MARK: - Collections

struct CollectionsListView: View {
    @Environment(AppModel.self) private var model
    @State private var collections: [BookCollection] = []
    @State private var isLoading = true

    var body: some View {
        List(collections) { collection in
            NavigationLink(value: Route.collection(collection)) {
                HStack(spacing: 12) {
                    if let first = collection.books?.first {
                        CoverImage(itemId: first.id, width: 160, cornerRadius: 6).frame(width: 56, height: 56)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(collection.name).font(.body.weight(.medium))
                        Text("\(collection.books?.count ?? 0) books")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if isLoading && collections.isEmpty {
                ProgressView()
            } else if !isLoading && collections.isEmpty {
                ContentUnavailableView("No Collections", systemImage: "rectangle.stack")
            }
        }
        .navigationTitle("Collections")
        .task(id: model.selectedLibrary?.id) {
            guard let library = model.selectedLibrary else { return }
            defer { isLoading = false }
            if let response = try? await model.client.send(API.collections(libraryId: library.id)) {
                collections = response.results
            }
        }
    }
}

struct CollectionDetailView: View {
    let collection: BookCollection

    var body: some View {
        List(collection.books ?? []) { item in
            NavigationLink(value: Route.item(item)) {
                BookRow(item: item)
            }
        }
        .listStyle(.plain)
        .navigationTitle(collection.name)
    }
}
