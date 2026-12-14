import AVKit
import SwiftUI

struct NowPlayingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var tint: Color = Color(white: 0.25)
    @State private var scrubTime: Double?
    @State private var showingList = false
    @State private var bookmarkAdded = false

    var body: some View {
        let player = model.player
        ZStack {
            background
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 12)
                artwork(player: player)
                Spacer(minLength: 20)
                titles(player: player)
                scrubber(player: player)
                    .padding(.top, 20)
                transport(player: player)
                    .padding(.top, 18)
                Spacer(minLength: 16)
                bottomBar(player: player)
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 8)
        }
        .environment(\.colorScheme, .dark)
        .sheet(isPresented: $showingList) {
            ChaptersBookmarksSheet()
                .presentationDetents([.medium, .large])
                .preferredColorScheme(.dark)
        }
        .sensoryFeedback(.success, trigger: bookmarkAdded)
        .onChange(of: player.hasItem) { _, hasItem in
            if !hasItem { dismiss() }
        }
        .alert("Playback Problem", isPresented: Binding(
            get: { model.player.errorMessage != nil },
            set: { if !$0 { model.player.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.player.errorMessage ?? "")
        }
    }

    // MARK: Pieces

    private var background: some View {
        ZStack {
            Color.black
            LinearGradient(
                colors: [tint.opacity(0.95), tint.opacity(0.55), .black],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: tint)
    }

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.headline)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("nowPlaying.close")

            Spacer()

            if let item = model.player.item {
                Menu {
                    Button {
                        addBookmark()
                    } label: {
                        Label("Add Bookmark", systemImage: "bookmark")
                    }
                    Button {
                        Task { await model.setFinished(item, finished: true) }
                    } label: {
                        Label("Mark as Finished", systemImage: "checkmark.circle")
                    }
                    Button(role: .destructive) {
                        Task { await model.player.stop() }
                    } label: {
                        Label("Stop Playback", systemImage: "stop.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.headline)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("More")
            }
        }
        .padding(.top, 8)
    }

    private func artwork(player: PlayerController) -> some View {
        Group {
            if let item = player.item {
                CoverImage(itemId: item.id, width: 900, cornerRadius: 14) { image in
                    Task {
                        if let color = await CoverColors.average(of: image) {
                            tint = Color(uiColor: color)
                        }
                    }
                }
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 24, y: 14)
        .scaleEffect(player.isPlaying ? 1 : 0.86)
        .animation(.spring(response: 0.45, dampingFraction: 0.72), value: player.isPlaying)
        .frame(maxWidth: 360)
    }

    private func titles(player: PlayerController) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(player.currentChapter?.title ?? player.item?.title ?? "")
                .font(.title3.weight(.bold))
                .lineLimit(2)
            Text(subtitle(player: player))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func subtitle(player: PlayerController) -> String {
        guard let item = player.item else { return "" }
        if player.chapters.count > 1 {
            return "\(item.title) · \(item.authorLine)"
        }
        return item.authorLine
    }

    private func scrubber(player: PlayerController) -> some View {
        let chapter = player.currentChapter
        let start = chapter?.start ?? 0
        let length = max(player.chapterDuration, 1)
        let elapsed = (scrubTime ?? player.currentTime) - start
        return VStack(spacing: 6) {
            Slider(
                value: Binding(
                    get: { min(max(0, elapsed), length) },
                    set: { scrubTime = start + $0 }
                ),
                in: 0...length,
                onEditingChanged: { editing in
                    if !editing, let target = scrubTime {
                        player.seek(to: target)
                        scrubTime = nil
                    }
                }
            )
            .tint(.white)
            .accessibilityLabel("Chapter position")
            .accessibilityValue("\(TimeFormat.clock(max(0, elapsed))) of \(TimeFormat.clock(length))")

            HStack {
                Text(TimeFormat.clock(max(0, elapsed)))
                    .accessibilityIdentifier("nowPlaying.elapsed")
                Spacer()
                if player.isBuffering && player.isPlaying {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(chapterPositionText(player: player))
                }
                Spacer()
                Text("-" + TimeFormat.clock(max(0, length - elapsed)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func chapterPositionText(player: PlayerController) -> String {
        let remaining = TimeFormat.remaining(player.remainingInBook)
        if let index = player.currentChapterIndex, player.chapters.count > 1 {
            return "Ch. \(index + 1) of \(player.chapters.count) · \(remaining)"
        }
        return remaining
    }

    private func transport(player: PlayerController) -> some View {
        HStack {
            Button {
                player.previousChapter()
            } label: {
                Image(systemName: "backward.end.fill").font(.title3)
            }
            .accessibilityLabel("Previous chapter")

            Spacer()

            Button {
                player.skipBackward()
            } label: {
                Image(systemName: SkipSymbol.backward(model.settings.skipBackwardInterval)).font(.system(size: 30))
            }
            .accessibilityLabel("Skip back \(Int(model.settings.skipBackwardInterval)) seconds")

            Spacer()

            Button {
                player.togglePlayPause()
            } label: {
                ZStack {
                    if player.isBusy {
                        ProgressView().controlSize(.large)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 44))
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 76, height: 76)
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Spacer()

            Button {
                player.skipForward()
            } label: {
                Image(systemName: SkipSymbol.forward(model.settings.skipForwardInterval)).font(.system(size: 30))
            }
            .accessibilityLabel("Skip forward \(Int(model.settings.skipForwardInterval)) seconds")

            Spacer()

            Button {
                player.nextChapter()
            } label: {
                Image(systemName: "forward.end.fill").font(.title3)
            }
            .accessibilityLabel("Next chapter")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .sensoryFeedback(.impact(weight: .light), trigger: player.isPlaying)
    }

    private func bottomBar(player: PlayerController) -> some View {
        HStack(spacing: 0) {
            speedMenu(player: player)
                .frame(maxWidth: .infinity)
            sleepMenu(player: player)
                .frame(maxWidth: .infinity)
            RoutePickerView()
                .frame(width: 44, height: 44)
                .frame(maxWidth: .infinity)
            Button {
                addBookmark()
            } label: {
                Image(systemName: "bookmark")
            }
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Add bookmark")
            Button {
                showingList = true
            } label: {
                Image(systemName: "list.bullet")
            }
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Chapters and bookmarks")
            .accessibilityIdentifier("nowPlaying.list")
        }
        .font(.title3)
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .frame(height: 54)
        .glassEffect(.regular, in: .capsule)
    }

    private func speedMenu(player: PlayerController) -> some View {
        Menu {
            Picker("Playback Speed", selection: Binding(
                get: { player.rate },
                set: { player.setRate($0) }
            )) {
                ForEach(AppSettings.playbackRates, id: \.self) { rate in
                    Text(TimeFormat.rate(rate)).tag(rate)
                }
            }
        } label: {
            Text(TimeFormat.rate(player.rate))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Playback speed \(TimeFormat.rate(player.rate))")
    }

    private func sleepMenu(player: PlayerController) -> some View {
        Menu {
            if player.sleepTimer.isActive {
                Button(role: .destructive) {
                    player.cancelSleepTimer()
                } label: {
                    Label("Turn Off Timer", systemImage: "moon.zzz")
                }
                if player.sleepTimer.remaining != nil {
                    Button {
                        player.sleepTimer.extend(minutes: 10)
                    } label: {
                        Label("Add 10 Minutes", systemImage: "plus")
                    }
                }
                Divider()
            }
            if player.chapters.count > 1 {
                Button {
                    player.startSleepTimerAtEndOfChapter()
                } label: {
                    Label("End of Chapter", systemImage: "book.pages")
                }
            }
            ForEach(SleepTimer.presets.reversed(), id: \.self) { minutes in
                Button("\(minutes) Minutes") {
                    player.startSleepTimer(minutes: minutes)
                }
            }
        } label: {
            if let remaining = player.sleepTimer.remaining {
                Text(TimeFormat.clock(remaining))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.tint)
                    .frame(minWidth: 44, minHeight: 44)
            } else {
                Image(systemName: player.sleepTimer.isActive ? "moon.zzz.fill" : "moon.zzz")
                    .foregroundStyle(player.sleepTimer.isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.white))
                    .frame(minWidth: 44, minHeight: 44)
            }
        }
        .accessibilityLabel("Sleep timer, \(player.sleepTimer.label)")
    }

    private func addBookmark() {
        let player = model.player
        guard let item = player.item else { return }
        let chapterTitle = player.currentChapter?.title ?? item.title
        let title = "\(chapterTitle) · \(TimeFormat.clock(player.chapterElapsed))"
        Task { await model.addBookmark(itemId: item.id, time: player.currentTime, title: title) }
        bookmarkAdded.toggle()
    }
}

/// AirPlay / Bluetooth route picker.
struct RoutePickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        view.tintColor = .white
        view.activeTintColor = .tintColor
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
