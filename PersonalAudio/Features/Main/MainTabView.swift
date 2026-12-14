import SwiftUI

struct MainTabView: View {
    enum TabID: Hashable {
        case home, library, downloads, search
    }

    @Environment(AppModel.self) private var model
    @State private var selection: TabID = .home
    @Namespace private var playerTransition

    var body: some View {
        @Bindable var player = model.player
        TabView(selection: $selection) {
            Tab("Home", systemImage: "house.fill", value: TabID.home) {
                HomeView()
            }
            Tab("Library", systemImage: "books.vertical.fill", value: TabID.library) {
                LibraryView()
            }
            Tab("Downloads", systemImage: "arrow.down.circle.fill", value: TabID.downloads) {
                DownloadsView()
            }
            Tab(value: TabID.search, role: .search) {
                SearchView()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            MiniPlayerView()
                .matchedTransitionSource(id: "now-playing", in: playerTransition)
        }
        .fullScreenCover(isPresented: $player.isNowPlayingPresented) {
            NowPlayingView()
                .navigationTransition(.zoom(sourceID: "now-playing", in: playerTransition))
        }
        .alert("Playback Problem", isPresented: Binding(
            get: { model.player.errorMessage != nil && !model.player.isNowPlayingPresented },
            set: { if !$0 { model.player.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.player.errorMessage ?? "")
        }
    }
}
