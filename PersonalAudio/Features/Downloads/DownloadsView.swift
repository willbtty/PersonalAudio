import SwiftUI

struct DownloadsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingDeleteAll = false

    var body: some View {
        NavigationStack {
            List {
                if !model.downloads.activeDownloads.isEmpty {
                    Section("Downloading") {
                        ForEach(model.downloads.activeDownloads, id: \.item.id) { download in
                            HStack(spacing: 12) {
                                CoverImage(itemId: download.item.id, width: 160, cornerRadius: 6)
                                    .frame(width: 56, height: 56)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(download.item.title).font(.body.weight(.medium)).lineLimit(1)
                                    if let error = download.errorMessage {
                                        Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
                                    } else {
                                        ProgressView(value: download.progress)
                                        Text(download.fileNames.isEmpty ? "Preparing…" : "\(Int(download.progress * 100))%")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    Task { await model.downloads.cancel(download.item.id) }
                                } label: {
                                    Label("Cancel", systemImage: "xmark")
                                }
                                if download.errorMessage != nil {
                                    Button {
                                        Task { await model.downloads.retry(download.item.id) }
                                    } label: {
                                        Label("Retry", systemImage: "arrow.clockwise")
                                    }
                                    .tint(.blue)
                                }
                            }
                        }
                    }
                }

                if !model.downloads.sortedBooks.isEmpty {
                    Section {
                        ForEach(model.downloads.sortedBooks) { book in
                            NavigationLink(value: Route.item(book.item)) {
                                BookRow(item: book.item, detail: nil)
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    Task {
                                        await model.player.stopIfPlaying(itemId: book.id)
                                        await model.downloads.delete(book.id)
                                    }
                                } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        Text("Downloaded")
                    } footer: {
                        Text("\(model.downloads.sortedBooks.count) \(model.downloads.sortedBooks.count == 1 ? "book" : "books") · \(TimeFormat.bytes(model.downloads.totalBytes))")
                    }
                }
            }
            .overlay {
                if model.downloads.sortedBooks.isEmpty && model.downloads.activeDownloads.isEmpty {
                    ContentUnavailableView(
                        "No Downloads",
                        systemImage: "arrow.down.circle",
                        description: Text("Download books from their page to listen offline.")
                    )
                }
            }
            .navigationTitle("Downloads")
            .toolbar {
                if !model.downloads.sortedBooks.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button(role: .destructive) {
                                confirmingDeleteAll = true
                            } label: {
                                Label("Remove All Downloads", systemImage: "trash")
                            }
                        } label: {
                            Label("More", systemImage: "ellipsis")
                        }
                    }
                }
            }
            .confirmationDialog("Remove all downloaded books from this iPhone?", isPresented: $confirmingDeleteAll, titleVisibility: .visible) {
                Button("Remove All", role: .destructive) {
                    Task {
                        if model.player.isLocalPlayback { await model.player.stop() }
                        await model.downloads.deleteAll()
                    }
                }
            }
            .withRoutes()
        }
    }
}
