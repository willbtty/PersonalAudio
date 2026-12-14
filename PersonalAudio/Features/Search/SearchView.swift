import SwiftUI

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var results: SearchResults?
    @State private var isSearching = false

    var body: some View {
        NavigationStack {
            List {
                if let results {
                    if let books = results.book, !books.isEmpty {
                        Section("Books") {
                            ForEach(books, id: \.libraryItem.id) { match in
                                NavigationLink(value: Route.item(match.libraryItem)) {
                                    BookRow(item: match.libraryItem)
                                }
                            }
                        }
                    }
                    if let series = results.series, !series.isEmpty {
                        Section("Series") {
                            ForEach(series, id: \.series.id) { match in
                                NavigationLink(value: Route.series(SeriesRef(id: match.series.id, name: match.series.name))) {
                                    HStack(spacing: 12) {
                                        if let first = match.books?.first {
                                            CoverImage(itemId: first.id, width: 160, cornerRadius: 6).frame(width: 44, height: 44)
                                        } else {
                                            Image(systemName: "square.stack").frame(width: 44, height: 44)
                                        }
                                        Text(match.series.name)
                                    }
                                }
                            }
                        }
                    }
                    if let authors = results.authors, !authors.isEmpty {
                        Section("Authors") {
                            ForEach(authors) { author in
                                NavigationLink(value: Route.author(AuthorRef(id: author.id, name: author.name))) {
                                    HStack(spacing: 12) {
                                        AuthorImage(authorId: author.id, hasImage: author.imagePath != nil, width: 120)
                                            .frame(width: 44, height: 44)
                                        Text(author.name)
                                    }
                                }
                            }
                        }
                    }
                    if let narrators = results.narrators, !narrators.isEmpty {
                        Section("Narrators") {
                            ForEach(narrators, id: \.name) { narrator in
                                HStack {
                                    Image(systemName: "mic").foregroundStyle(.secondary)
                                    Text(narrator.name)
                                    Spacer()
                                    if let count = narrator.numBooks {
                                        Text("\(count)").foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .overlay {
                if query.isEmpty {
                    ContentUnavailableView("Search Your Library", systemImage: "magnifyingglass", description: Text("Find books, series, authors and narrators."))
                } else if isSearching && results == nil {
                    ProgressView()
                } else if let results, results.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else if model.isOffline {
                    ContentUnavailableView("Offline", systemImage: "wifi.slash", description: Text("Search needs a connection to your server."))
                }
            }
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Books, authors, series")
            .task(id: query) {
                await search()
            }
            .withRoutes()
        }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let library = model.selectedLibrary else {
            results = nil
            return
        }
        // Debounce: `.task(id:)` cancels this when the query changes.
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        isSearching = true
        defer { isSearching = false }
        if let response = try? await model.client.send(API.search(libraryId: library.id, query: text)), !Task.isCancelled {
            results = response
        }
    }
}
