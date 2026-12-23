import SwiftUI

struct NovelView: View {
    /// A novel from a website's list has no chapters until it is loaded here.
    @State var novel: Novel
    @State private var problem: String?
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Router.self) private var router
    @State private var wholeSummary = false

    private var progress: ReadingProgress? { library.progress(novel) }

    var body: some View {
        List {
            Section {
                header
                actions
                if !novel.summary.isEmpty {
                    Text(novel.summary).font(.callout).foregroundStyle(.secondary).lineLimit(wholeSummary ? nil : 5)
                        .onTapGesture { withAnimation { wholeSummary.toggle() } }
                        .accessibilityHint("Tap to see more")
                }
                if let credit = novel.credit { terms(credit) }
            }
            .listRowSeparator(.hidden)
            Section("Chapters") {
                if let problem {
                    ProblemView(message: problem) { Task { await load() } }.listRowSeparator(.hidden)
                } else if novel.chapters.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding().listRowSeparator(.hidden)
                }
                ForEach(novel.chapters) { ref in
                    Button {
                        router.reader = target(ref)
                    } label: {
                        HStack {
                            Text(ref.title).lineLimit(2)
                            Spacer()
                            if ref.url == progress?.chapter.url {
                                Image(systemName: "bookmark.fill").foregroundStyle(Color.jade)
                                    .accessibilityLabel("You are here")
                            }
                        }
                        .foregroundStyle(ref.number < progress?.chapter.number ?? 0 ? .secondary : .primary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.plain)
        .task { await load() }
        .navigationTitle(novel.title)
        .inlineTitle()
        .toolbar {
            Button {
                library.toggleBookmark(novel)
            } label: {
                Label(
                    library.isBookmarked(novel) ? "Remove bookmark" : "Bookmark",
                    systemImage: library.isBookmarked(novel) ? "bookmark.fill" : "bookmark")
            }
            .disabled(novel.chapters.isEmpty)
        }
    }

    private func load() async {
        problem = nil
        do {
            novel = try await NovelLoader.shared.open(library.entries[novel.id]?.novel ?? novel)
            library.refresh([novel])
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    private func terms(_ credit: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(credit).foregroundStyle(.secondary)
            HStack(spacing: 20) {
                if let license = novel.license { Link("License", destination: license) }
                if let site = novel.website() { Link("On the website of \(site.name)", destination: novel.url) }
            }
        }
        .font(.caption2)
        .buttonStyle(.borderless)  // otherwise a tap anywhere in the row opens both
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            CoverImage(novel: novel, width: 104)
            VStack(alignment: .leading, spacing: 6) {
                Text(novel.title).font(.title3.bold())
                if !novel.author.isEmpty { Text(novel.author).foregroundStyle(.secondary) }
                Text(novel.isComplete ? "Completed" : "Ongoing").font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.jade)
                if !novel.genres.isEmpty {
                    Text(novel.genres.joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var actions: some View {
        let ref = progress?.chapter ?? novel.start ?? novel.chapters.first
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    if let ref { listen(target(ref)) }
                } label: {
                    ListenLabel(title: progress == nil ? "Listen" : "Continue")
                }
                .buttonStyle(.borderedProminent)
                Button {
                    if let ref { router.reader = target(ref) }
                } label: {
                    ReadLabel()
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .disabled(ref == nil)
            if let progress { Text(progress.label).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
        }
    }

    private func target(_ ref: ChapterRef) -> ReaderTarget { ReaderTarget(novel: novel, ref: ref, saved: progress) }

    private func listen(_ target: ReaderTarget) {
        player.listen(from: target)
        router.reader = target
    }
}
