import SwiftUI

struct DiscoverView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @AppStorage(NovelLoader.addressKey) private var address = ""
    @State private var text = ""
    /// The novels in the folder, and why they can't be shown.
    @State private var inFolder: [Novel]?
    @State private var folderProblem: String?
    /// The list of a website, or what a search has found there.
    @State private var shelf = websites.flatMap(\.shelves).first
    @State private var novels: [Novel]?
    @State private var next: URL?
    @State private var problem: String?
    /// The `request` that `novels` was loaded for.
    @State private var loaded = ""

    private var request: String { "\(shelf?.url.absoluteString ?? "") \(text)" }
    /// nil in an app without any website.
    private var site: (any Website)? { websites.first { $0.shelves.contains { $0 == shelf } } }
    private var foundInFolder: [Novel]? {
        text.isEmpty ? inFolder : inFolder?.filter { "\($0.title) \($0.author)".localizedStandardContains(text) }
    }

    var body: some View {
        List {
            if foundInFolder?.isEmpty != true || folderProblem != nil {
                Section(address.isEmpty ? "Written for this app" : "Your novels") {
                    rows(foundInFolder, folderProblem) { await loadFolder(refresh: true) }
                }
            }
            if let site {
                Section(site.name) {
                    shelves
                    rows(novels, novels == nil ? problem : nil) { await load() }
                    if next != nil {
                        VStack {
                            if let problem { Text(problem).font(.footnote).foregroundStyle(.secondary) }
                            Button("More") { Task { await loadMore() } }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Discover")
        .searchBar(text: $text, prompt: site.map { "Search \($0.name)" } ?? "Search")
        .refreshable { await loadFolder(refresh: true) }
        #if os(macOS)
        .toolbar {  // a list can't be pulled down there
            Button("Reload", systemImage: "arrow.clockwise") { Task { await loadFolder(refresh: true) } }
            .keyboardShortcut("r")
        }
        #endif
        .task(id: address) { await loadFolder() }
        .task(id: request) {
            // SwiftUI also starts this again when the reader comes back from a novel.
            if novels != nil, loaded == request { return }
            if !text.isEmpty, (try? await Task.sleep(for: .seconds(0.7))) == nil { return }  // still typing
            await load()
        }
    }

    private var shelves: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(websites.flatMap(\.shelves), id: \.self) { one in
                    Button(one.name) { shelf = one }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(one == shelf ? .jade : .secondary)
                        .accessibilityAddTraits(one == shelf ? .isSelected : [])
                }
            }
        }
        .listRowSeparator(.hidden)
    }

    @ViewBuilder
    private func rows(_ novels: [Novel]?, _ problem: String?, retry: @escaping () async -> Void) -> some View {
        if let problem {
            ProblemView(message: problem) { Task { await retry() } }.listRowSeparator(.hidden)
        } else if let novels {
            ForEach(novels) { novel in NavigationLink(value: novel) { NovelRow(novel: novel) } }
            if novels.isEmpty { Text("Nothing found").foregroundStyle(.secondary).listRowSeparator(.hidden) }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding().listRowSeparator(.hidden)
        }
    }

    private func loadFolder(refresh: Bool = false) async {
        folderProblem = nil
        do {
            let novels = try await NovelLoader.shared.novels(refresh: refresh)
            inFolder = novels
            library.refresh(novels)
            if refresh { player.forgetText() }
        } catch is CancellationError {
        } catch {
            folderProblem = error.localizedDescription
        }
    }

    private func load() async {
        guard let site, let shelf else { return }
        (novels, next, problem, loaded) = (nil, nil, nil, request)
        do {
            let url = text.isEmpty ? shelf.url : site.search(text)
            let list = try await NovelLoader.shared.list(url, from: site, for: text)
            (novels, next) = (list.novels, list.next)
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard let site, let url = next else { return }
        do {
            let list = try await NovelLoader.shared.list(url, from: site, for: text)
            guard next == url else { return }  // the reader has turned to another list meanwhile
            novels? += list.novels.filter { new in novels?.contains { $0.id == new.id } == false }
            (next, problem) = (list.next, nil)
        } catch {
            if next == url { problem = error.localizedDescription }
        }
    }
}
