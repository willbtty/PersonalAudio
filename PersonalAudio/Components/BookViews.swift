import SwiftUI

/// Thin progress bar drawn under covers.
struct ProgressLine: View {
    let fraction: Double
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.35))
                Capsule().fill(.tint).frame(width: proxy.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Cover + title + author, used in grids and shelves.
struct BookTile: View {
    let item: LibraryItem
    var showsText = true

    @Environment(AppModel.self) private var model

    var body: some View {
        let progress = model.mediaProgress(for: item.id)
        let state = model.downloads.state(for: item.id)
        VStack(alignment: .leading, spacing: 6) {
            CoverImage(itemId: item.id, width: 300)
                .overlay(alignment: .bottom) {
                    if let progress, progress.fraction > 0, progress.isFinished != true {
                        ProgressLine(fraction: progress.fraction)
                            .padding(6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if progress?.isFinished == true {
                        Badge(systemImage: "checkmark")
                    } else if state == .downloaded {
                        Badge(systemImage: "arrow.down")
                    }
                }
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
            if showsText {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                    Text(item.authorLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.title), by \(item.authorLine)")
        .accessibilityValue(accessibilityProgress(progress))
    }

    private func accessibilityProgress(_ progress: MediaProgress?) -> String {
        guard let progress else { return "" }
        if progress.isFinished == true { return "Finished" }
        if progress.fraction > 0 { return "\(Int(progress.fraction * 100)) percent listened" }
        return ""
    }
}

struct Badge: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(5)
            .background(.black.opacity(0.55), in: Circle())
            .padding(6)
    }
}

/// A row with a small cover, used in lists (series, search, downloads, collections).
struct BookRow: View {
    let item: LibraryItem
    var detail: String? = nil

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(itemId: item.id, width: 160, cornerRadius: 6)
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 2) {
                if let detail {
                    Text(detail)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                }
                Text(item.title)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                Text(item.authorLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let progress = model.mediaProgress(for: item.id), progress.fraction > 0 {
                    if progress.isFinished == true {
                        Label("Finished", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView(value: progress.fraction)
                            .frame(maxWidth: 140)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Shown at the top of screens when no server address can be reached.
struct OfflineBanner: View {
    var body: some View {
        Label("Offline · showing downloaded books", systemImage: "wifi.slash")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal)
    }
}

/// Library switcher + settings, shared by the Home and Library toolbars.
struct LibraryToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model
    @Binding var showingSettings: Bool

    var body: some ToolbarContent {
        if model.libraries.count > 1 {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    ForEach(model.libraries) { library in
                        Button {
                            model.selectLibrary(library)
                        } label: {
                            if library.id == model.selectedLibrary?.id {
                                Label(library.name, systemImage: "checkmark")
                            } else {
                                Text(library.name)
                            }
                        }
                    }
                } label: {
                    Label("Library", systemImage: "books.vertical")
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showingSettings = true
            } label: {
                Label("Settings", systemImage: "person.crop.circle")
            }
        }
    }
}
