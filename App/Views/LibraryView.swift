import SwiftUI

extension ReadingProgress {
    var label: String { "At \(chapter.title)" }
}

struct LibraryView: View {
    /// Shows the page Discover.
    let discover: () -> Void
    @Environment(Library.self) private var library

    var body: some View {
        List {
            if let entry = library.history.first, let progress = entry.progress {
                Section("Continue listening") {
                    ContinueCard(target: ReaderTarget(novel: entry.novel, progress: progress))
                }
            }
            Section("Saved novels") {
                if library.bookmarks.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Nothing here yet. Open a novel and tap its bookmark, and you find it here.")
                            .foregroundStyle(.secondary)
                        Button("Find a novel", action: discover).buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 6)
                }
                ForEach(library.bookmarks) { entry in
                    NavigationLink(value: entry.novel) { NovelRow(novel: entry.novel, note: entry.progress?.label) }
                        .swipeActions {
                            Button("Remove", role: .destructive) { library.toggleBookmark(entry.novel) }
                        }
                }
            }
        }
        .navigationTitle("Library")
    }
}

private struct ContinueCard: View {
    let target: ReaderTarget
    @Environment(Player.self) private var player
    @Environment(Router.self) private var router

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NovelRow(novel: target.novel, note: target.ref.title)
            HStack {
                Button {
                    player.listen(from: target)
                    router.reader = target
                } label: {
                    ListenLabel(title: "Listen")
                }
                .buttonStyle(.borderedProminent)
                Button {
                    router.reader = target
                } label: {
                    ReadLabel()
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
        .padding(.vertical, 4)
    }
}
