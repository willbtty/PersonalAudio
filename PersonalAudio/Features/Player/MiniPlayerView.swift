import SwiftUI

/// Lives in the tab bar's bottom accessory, like Music and Podcasts.
struct MiniPlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        let player = model.player
        HStack(spacing: 12) {
            if let item = player.item {
                CoverImage(itemId: item.id, width: 120, cornerRadius: 6)
                    .frame(width: placement == .inline ? 28 : 38, height: placement == .inline ? 28 : 38)

                VStack(alignment: .leading, spacing: 0) {
                    Text(player.currentChapter?.title ?? item.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if placement != .inline {
                        Text(item.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    player.togglePlayPause()
                } label: {
                    Group {
                        if player.isBusy || (player.isBuffering && player.isPlaying) {
                            ProgressView()
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .contentTransition(.symbolEffect(.replace))
                        }
                    }
                    .font(.title3)
                    .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                if placement != .inline {
                    Button {
                        player.skipForward()
                    } label: {
                        Image(systemName: SkipSymbol.forward(model.settings.skipForwardInterval))
                            .font(.title3)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Skip forward \(Int(model.settings.skipForwardInterval)) seconds")
                }
            } else {
                Image(systemName: "headphones")
                    .foregroundStyle(.secondary)
                Text("Not Playing")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 14)
        .contentShape(.rect)
        .onTapGesture {
            if player.hasItem {
                player.isNowPlayingPresented = true
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: player.isPlaying)
        .accessibilityAction(named: "Open Now Playing") {
            player.isNowPlayingPresented = true
        }
        .accessibilityIdentifier("miniPlayer")
    }
}

enum SkipSymbol {
    private static let available: Set<Int> = [5, 10, 15, 30, 45, 60, 75, 90]

    static func forward(_ seconds: Double) -> String {
        let value = Int(seconds)
        return available.contains(value) ? "goforward.\(value)" : "goforward"
    }

    static func backward(_ seconds: Double) -> String {
        let value = Int(seconds)
        return available.contains(value) ? "gobackward.\(value)" : "gobackward"
    }
}
