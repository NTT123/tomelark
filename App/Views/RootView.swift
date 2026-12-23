import SwiftUI

/// The four pages, and the reader above them.
struct RootView: View {
    enum Tab: Hashable { case library, discover, history, settings }
    @Environment(Router.self) private var router
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @AppStorage(Pref.appearance) private var appearance = Appearance.auto
    @State var tab = Tab.library

    var body: some View {
        @Bindable var router = router
        TabView(selection: $tab) {
            page { LibraryView(discover: { tab = .discover }) }
                .tabItem { Label("Library", systemImage: "books.vertical") }.tag(Tab.library)
            page { DiscoverView() }
                .tabItem { Label("Discover", systemImage: "magnifyingglass") }.tag(Tab.discover)
            page { HistoryView() }
                .tabItem { Label("History", systemImage: "clock") }.tag(Tab.history)
            page { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag(Tab.settings)
        }
        .tint(.jade)
        .fullScreen(item: $router.reader) { target in
            // What is shown full screen doesn't reliably inherit these from the tab view.
            ReaderView(target: target)
                .environment(library)
                .environment(player)
                .tint(.jade)
                .preferredColorScheme(appearance.scheme)
        }
        .preferredColorScheme(appearance.scheme)
    }

    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack {
            content().navigationDestination(for: Novel.self) { NovelView(novel: $0) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { MiniPlayer() }
    }
}
