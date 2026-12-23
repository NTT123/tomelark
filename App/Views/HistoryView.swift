import SwiftUI

struct HistoryView: View {
    @Environment(Library.self) private var library

    var body: some View {
        List {
            ForEach(library.history) { entry in
                NavigationLink(value: entry.novel) { NovelRow(novel: entry.novel, note: note(entry)) }
                    .swipeActions { Button("Delete", role: .destructive) { library.removeFromHistory(entry) } }
            }
        }
        .overlay {
            if library.history.isEmpty {
                ContentUnavailableView(
                    "No history yet", systemImage: "clock",
                    description: Text("Novels you read or listen to show up here."))
            }
        }
        .navigationTitle("History")
    }

    private func note(_ entry: LibraryEntry) -> String {
        let when = entry.openedAt.map { $0.formatted(.relative(presentation: .named)) }
        return [entry.progress?.chapter.title, when].compactMap { $0 }.joined(separator: " · ")
    }
}
