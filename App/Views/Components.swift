import SwiftUI

// Small things that several pages use.

/// The main action. White is set explicitly because the icon otherwise takes the tint and vanishes.
struct ListenLabel: View {
    let title: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "headphones")
            Text(title).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(.white).frame(maxWidth: .infinity)
    }
}

struct ReadLabel: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "book")
            Text("Read").lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity)
    }
}

struct CoverImage: View {
    let novel: Novel
    var width: CGFloat = 58

    var body: some View {
        AsyncImage(url: novel.cover) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                LinearGradient(colors: [.jade, .jade.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                Text(novel.title.prefix(1)).font(.system(size: width * 0.45, weight: .semibold, design: .serif))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: width, height: width * 1.42)
        .clipShape(RoundedRectangle(cornerRadius: width > 80 ? 8 : 5))
        .accessibilityHidden(true)
    }
}

struct NovelRow: View {
    let novel: Novel
    var note: String?

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(novel: novel)
            VStack(alignment: .leading, spacing: 4) {
                Text(novel.title).font(.headline).lineLimit(2)
                if !novel.author.isEmpty {
                    Text(novel.author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                if let note {
                    Text(note).font(.footnote).foregroundStyle(Color.jade).lineLimit(2)
                } else if !novel.chapters.isEmpty {
                    Text("\(novel.chapters.count) chapters" + (novel.isComplete ? " · Completed" : ""))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

struct ProblemView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary)
            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Try again", action: retry).buttonStyle(.bordered)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

func rateLabel(_ rate: Float) -> String {
    Double(rate).formatted(.number.precision(.fractionLength(0...2))) + "×"
}

extension View {
    @ViewBuilder func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// A search field that is always on screen. By default iOS hides it until the list is pulled down.
    @ViewBuilder func searchBar(text: Binding<String>, prompt: String) -> some View {
        #if os(iOS)
        searchable(text: text, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
        #else
        searchable(text: text, prompt: Text(prompt))
        #endif
    }

    /// Covers the whole screen on the iPhone. The Mac has no such thing and shows a sheet.
    @ViewBuilder func fullScreen<Item: Identifiable, Content: View>(
        item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        #if os(iOS)
        fullScreenCover(item: item, content: content)
        #else
        sheet(item: item) { content($0).frame(width: 390, height: 780) }
        #endif
    }
}
