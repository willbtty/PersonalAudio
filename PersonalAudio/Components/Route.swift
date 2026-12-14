import SwiftUI

/// Navigation destinations shared by every tab.
enum Route: Hashable {
    case item(LibraryItem)
    case series(SeriesRef)
    case author(AuthorRef)
    case collection(BookCollection)
    case allBooks
    case allSeries
    case allAuthors
    case allCollections
}

struct RouteDestinations: ViewModifier {
    func body(content: Content) -> some View {
        content.navigationDestination(for: Route.self) { route in
            switch route {
            case .item(let item):
                ItemDetailView(item: item)
            case .series(let series):
                SeriesDetailView(series: series)
            case .author(let author):
                AuthorDetailView(author: author)
            case .collection(let collection):
                CollectionDetailView(collection: collection)
            case .allBooks:
                BooksGridView()
            case .allSeries:
                SeriesListView()
            case .allAuthors:
                AuthorsGridView()
            case .allCollections:
                CollectionsListView()
            }
        }
    }
}

extension View {
    func withRoutes() -> some View {
        modifier(RouteDestinations())
    }
}
