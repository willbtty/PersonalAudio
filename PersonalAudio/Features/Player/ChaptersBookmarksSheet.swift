import SwiftUI

struct ChaptersBookmarksSheet: View {
    enum ListKind: String, CaseIterable, Identifiable {
        case chapters = "Chapters"
        case bookmarks = "Bookmarks"
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var tab: ListKind = .chapters
    @State private var renaming: Bookmark?
    @State private var newTitle = ""

    var body: some View {
        NavigationStack {
            Group {
                switch tab {
                case .chapters: chapterList
                case .bookmarks: bookmarkList
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $tab) {
                        ForEach(ListKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .alert("Rename Bookmark", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            )) {
                TextField("Title", text: $newTitle)
                Button("Save") {
                    if let bookmark = renaming {
                        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !title.isEmpty {
                            Task { await model.renameBookmark(bookmark, to: title) }
                        }
                    }
                    renaming = nil
                }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
        }
    }

    private var chapterList: some View {
        let player = model.player
        return ScrollViewReader { proxy in
            List {
                ForEach(Array(player.chapters.enumerated()), id: \.element.id) { index, chapter in
                    let isCurrent = index == player.currentChapterIndex
                    Button {
                        player.seek(to: chapter.start)
                        if !player.isPlaying { player.resume() }
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Group {
                                if isCurrent {
                                    Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                                        .foregroundStyle(.tint)
                                } else {
                                    Text("\(index + 1)").foregroundStyle(.secondary)
                                }
                            }
                            .font(.subheadline.monospacedDigit())
                            .frame(width: 28, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(chapter.title)
                                    .fontWeight(isCurrent ? .semibold : .regular)
                                    .foregroundStyle(chapter.end <= player.currentTime && !isCurrent ? .secondary : .primary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Text(TimeFormat.clock(chapter.duration))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .id(chapter.id)
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
                }
            }
            .listStyle(.plain)
            .onAppear {
                if let chapter = player.currentChapter {
                    proxy.scrollTo(chapter.id, anchor: .center)
                }
            }
        }
    }

    @ViewBuilder
    private var bookmarkList: some View {
        let player = model.player
        let bookmarks = player.item.map { model.bookmarkList(for: $0.id) } ?? []
        if bookmarks.isEmpty {
            ContentUnavailableView {
                Label("No Bookmarks", systemImage: "bookmark")
            } description: {
                Text("Tap the bookmark button while listening to save your place.")
            } actions: {
                Button("Add Bookmark Here") { addBookmark() }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            List {
                ForEach(bookmarks) { bookmark in
                    Button {
                        player.seek(to: bookmark.time)
                        if !player.isPlaying { player.resume() }
                        dismiss()
                    } label: {
                        HStack {
                            Image(systemName: "bookmark.fill").foregroundStyle(.tint)
                            Text(bookmark.title).lineLimit(2)
                            Spacer()
                            Text(TimeFormat.clock(bookmark.time))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Task { await model.deleteBookmark(bookmark) }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button {
                            newTitle = bookmark.title
                            renaming = bookmark
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        .tint(.orange)
                    }
                    .contextMenu {
                        Button {
                            newTitle = bookmark.title
                            renaming = bookmark
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            Task { await model.deleteBookmark(bookmark) }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
            .listStyle(.plain)
            .safeAreaInset(edge: .bottom) {
                Button {
                    addBookmark()
                } label: {
                    Label("Add Bookmark Here", systemImage: "bookmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .padding()
            }
        }
    }

    private func addBookmark() {
        let player = model.player
        guard let item = player.item else { return }
        let chapterTitle = player.currentChapter?.title ?? item.title
        let title = "\(chapterTitle) · \(TimeFormat.clock(player.chapterElapsed))"
        Task { await model.addBookmark(itemId: item.id, time: player.currentTime, title: title) }
    }
}
