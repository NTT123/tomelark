import SwiftUI

@main
struct TomelarkApp: App {
    @State private var library: Library
    @State private var player: Player
    @State private var router = Router()
    @Environment(\.scenePhase) private var phase

    init() {
        EventLog.shared.add("==== app opened")
        let library = Library()
        let player = Player()
        player.onProgress = { [weak library] novel, chapter, paragraph, offset in
            library?.record(novel, chapter, paragraph: paragraph, offset: offset)
        }
        player.onPause = { [weak library] in library?.save() }
        _library = State(initialValue: library)
        _player = State(initialValue: player)
        #if os(macOS)
        NSApplication.shared.setActivationPolicy(.regular)
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(player)
                .environment(router)
                .task {
                    await SpeechAudio.shared.trimCache()
                    if let novels = try? await NovelLoader.shared.novels() { library.refresh(novels) }  // new chapters
                }
        }
        .onChange(of: phase) { _, now in
            EventLog.shared.add("screen: \(now)")
            if now == .active { library.load() } else { library.save() }
        }
        #if os(macOS)
        .defaultSize(width: 400, height: 800)
        #endif
    }
}
