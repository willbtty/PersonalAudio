import SwiftUI
import UIKit

struct ItemDetailView: View {
    @Environment(AppModel.self) private var model
    @State private var item: LibraryItem
    @State private var tint: Color = .clear
    @State private var loadFailed = false
    @State private var confirmingDelete = false

    init(item: LibraryItem) {
        _item = State(initialValue: item)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                header
                actions
                progressSummary
                if let description = item.media.metadata.plainDescription {
                    ExpandableText(text: description)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                detailsGrid
                chaptersSection
            }
            .padding()
        }
        .background {
            LinearGradient(colors: [tint.opacity(0.45), tint.opacity(0.12), .clear], startPoint: .top, endPoint: .center)
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.4), value: tint)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    let finished = model.mediaProgress(for: item.id)?.isFinished == true
                    Button {
                        Task { await model.setFinished(item, finished: !finished) }
                    } label: {
                        Label(finished ? "Mark as Not Finished" : "Mark as Finished",
                              systemImage: finished ? "arrow.uturn.backward.circle" : "checkmark.circle")
                    }
                    if model.downloads.state(for: item.id) == .downloaded {
                        Button(role: .destructive) {
                            confirmingDelete = true
                        } label: {
                            Label("Remove Download", systemImage: "trash")
                        }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
        }
        .confirmationDialog("Remove the downloaded copy of this book?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Remove Download", role: .destructive) {
                Task {
                    await model.player.stopIfPlaying(itemId: item.id)
                    await model.downloads.delete(item.id)
                }
            }
        }
        .task(id: item.id) {
            await loadDetails()
        }
    }

    // MARK: Sections

    private var header: some View {
        VStack(spacing: 14) {
            CoverImage(itemId: item.id, width: 800, cornerRadius: 12) { image in
                Task {
                    if let color = await CoverColors.average(of: image) {
                        tint = Color(uiColor: color)
                    }
                }
            }
            .frame(maxWidth: 250)
            .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
            .padding(.top, 8)

            VStack(spacing: 6) {
                Text(item.title)
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                if let subtitle = item.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                authorLinks
                if let narrator = item.narratorLine {
                    Text("Narrated by \(narrator)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if let series = item.media.metadata.series?.first {
                    NavigationLink(value: Route.series(series)) {
                        Text(seriesLabel(series))
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                }
            }
        }
    }

    @ViewBuilder
    private var authorLinks: some View {
        if let authors = item.media.metadata.authors, !authors.isEmpty {
            HStack(spacing: 4) {
                ForEach(Array(authors.prefix(3))) { author in
                    NavigationLink(value: Route.author(author)) {
                        Text(author.name)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                    if author.id != authors.prefix(3).last?.id {
                        Text(",").foregroundStyle(.secondary)
                    }
                }
            }
            .font(.headline)
        } else {
            Text(item.authorLine)
                .font(.headline)
                .foregroundStyle(.secondary)
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button {
                Task { await model.player.play(item) }
                model.player.isNowPlayingPresented = true
            } label: {
                Label(playLabel, systemImage: isCurrentAndPlaying ? "waveform" : "play.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .accessibilityIdentifier("item.play")

            DownloadButton(item: item)
                .accessibilityIdentifier("item.download")
        }
    }

    @ViewBuilder
    private var progressSummary: some View {
        if let progress = model.mediaProgress(for: item.id), progress.fraction > 0, progress.isFinished != true {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: progress.fraction)
                HStack {
                    Text("\(Int(progress.fraction * 100))% complete")
                    Spacer()
                    Text(TimeFormat.remaining(max(0, item.duration - (progress.currentTime ?? 0))))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        } else if model.mediaProgress(for: item.id)?.isFinished == true {
            Label("Finished", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    private var detailsGrid: some View {
        let metadata = item.media.metadata
        let raw: [(String, String?)] = [
            ("Length", item.duration > 0 ? TimeFormat.duration(item.duration) : nil),
            ("Chapters", chapterCountText),
            ("Published", metadata.publishedYear),
            ("Publisher", metadata.publisher),
            ("Genre", genreText),
            ("Language", metadata.language),
        ]
        let entries: [(String, String)] = raw.compactMap { entry in
            guard let value = entry.1, !value.isEmpty else { return nil }
            return (entry.0, value)
        }
        return VStack(spacing: 0) {
            ForEach(entries, id: \.0) { label, value in
                HStack(alignment: .firstTextBaseline) {
                    Text(label).foregroundStyle(.secondary)
                    Spacer()
                    Text(value).multilineTextAlignment(.trailing)
                }
                .font(.subheadline)
                .padding(.vertical, 8)
                if label != entries.last?.0 {
                    Divider()
                }
            }
        }
    }

    @ViewBuilder
    private var chaptersSection: some View {
        let chapters = item.media.chapters ?? []
        if !chapters.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Chapters")
                    .font(.title3.weight(.bold))
                    .padding(.bottom, 8)
                    .accessibilityAddTraits(.isHeader)
                ForEach(Array(chapters.enumerated()), id: \.element.id) { index, chapter in
                    Button {
                        Task { await model.player.play(item, from: chapter.start) }
                    } label: {
                        HStack {
                            Text("\(index + 1)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 28, alignment: .leading)
                            Text(chapter.title)
                                .lineLimit(1)
                            Spacer()
                            Text(TimeFormat.clock(chapter.duration))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 10)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
            }
        }
    }

    // MARK: Helpers

    private var isCurrentAndPlaying: Bool {
        model.player.item?.id == item.id && model.player.isPlaying
    }

    private var chapterCountText: String? {
        let count = item.media.chapters?.count ?? item.media.numChapters ?? 0
        return count > 0 ? String(count) : nil
    }

    private var genreText: String? {
        guard let genres = item.media.metadata.genres, !genres.isEmpty else { return nil }
        return genres.prefix(2).joined(separator: ", ")
    }

    private var playLabel: String {
        if isCurrentAndPlaying { return "Playing" }
        if let progress = model.mediaProgress(for: item.id), progress.fraction > 0, progress.isFinished != true {
            return "Resume"
        }
        return "Play"
    }

    private func seriesLabel(_ series: SeriesRef) -> String {
        if let sequence = series.sequence, !sequence.isEmpty {
            return "Book \(sequence) · \(series.name)"
        }
        return series.name
    }

    private func loadDetails() async {
        do {
            item = try await model.client.send(API.item(id: item.id))
        } catch {
            if let downloaded = model.downloads.downloadedBook(for: item.id) {
                item = downloaded.item
            } else {
                loadFailed = true
            }
        }
    }
}

/// Download / progress ring / downloaded indicator.
struct DownloadButton: View {
    let item: LibraryItem
    @Environment(AppModel.self) private var model

    var body: some View {
        let state = model.downloads.state(for: item.id)
        Button {
            switch state {
            case .notDownloaded:
                Task { await model.downloads.download(item) }
            case .failed:
                Task { await model.downloads.retry(item.id) }
            case .downloading:
                Task { await model.downloads.cancel(item.id) }
            case .downloaded:
                break
            }
        } label: {
            Group {
                switch state {
                case .notDownloaded:
                    Image(systemName: "arrow.down")
                case .downloading(let progress):
                    ZStack {
                        Circle().stroke(.tint.opacity(0.25), lineWidth: 3)
                        Circle()
                            .trim(from: 0, to: CGFloat(max(0.02, progress)))
                            .stroke(.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Image(systemName: "stop.fill").font(.system(size: 8))
                    }
                    .frame(width: 22, height: 22)
                case .downloaded:
                    Image(systemName: "checkmark")
                case .failed:
                    Image(systemName: "exclamationmark.circle")
                }
            }
            .font(.headline)
            .frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .disabled(state == .downloaded)
        .accessibilityLabel(accessibilityLabel(for: state))
    }

    private func accessibilityLabel(for state: DownloadManager.State) -> String {
        switch state {
        case .notDownloaded: "Download"
        case .downloading(let progress): "Downloading, \(Int(progress * 100)) percent. Tap to cancel."
        case .downloaded: "Downloaded"
        case .failed(let message): "Download failed: \(message). Tap to retry."
        }
    }
}

/// Description text that expands on tap.
struct ExpandableText: View {
    let text: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.callout)
                .lineLimit(expanded ? nil : 4)
                .animation(.easeInOut, value: expanded)
            Button(expanded ? "Less" : "More") {
                expanded.toggle()
            }
            .font(.callout.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
        }
    }
}
