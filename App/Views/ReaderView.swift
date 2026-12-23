import SwiftUI

/// A chapter to read, which marks the sentence that is being read aloud and follows it.
struct ReaderView: View {
    let novel: Novel
    private let loader: NovelLoader
    @State private var ref: ChapterRef
    @State private var chapter: Chapter?
    @State private var problem: String?
    @State private var attempt = 0
    /// The paragraph where the reader is: the saved one at first, and after scrolling by hand the one at the top of the
    /// screen. Near the end of a chapter, the page can't be moved so far that the saved one is at the top.
    @State private var here: Int
    /// What is at the top of the screen. The Mac doesn't say it before somebody scrolls.
    @State private var topParagraph: Int?
    /// Whether the reader has scrolled since the app put the page somewhere.
    @State private var scrolledByHand = false
    @State private var lastScroll = Date.distantPast
    @State private var heights = Heights()
    @State private var showDisplay = false

    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @AppStorage(Pref.appearance) private var appearance = Appearance.auto
    @AppStorage(Pref.font) private var font = ReaderFont.newYork
    @AppStorage(Pref.size) private var size = 19.0
    @AppStorage(Pref.spacing) private var spacing = 0.45

    init(target: ReaderTarget, loader: NovelLoader = .shared) {
        novel = target.novel
        self.loader = loader
        _ref = State(initialValue: target.ref)
        _here = State(initialValue: target.paragraph)
    }

    private var listening: Bool { player.isCurrent(ref) }
    private var spoken: SpeechSegment? { listening ? player.segment : nil }
    private var isRightToLeft: Bool {
        Locale.Language(identifier: novel.language).characterDirection == .rightToLeft
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            ReaderControls(
                listening: listening, canListen: chapter != nil, hasPrevious: neighbour(-1) != nil,
                hasNext: neighbour(1) != nil, listen: listenHere, move: move)
        }
        .foregroundStyle(appearance.ink(scheme))
        .background(appearance.page(scheme).ignoresSafeArea())
        .task(id: "\(ref.url)#\(attempt)") { await load() }
        .onChange(of: player.track?.chapter.ref.url) { old, _ in follow(from: old) }
        .onChange(of: topParagraph) { _, now in
            guard scrolledByHand, let now, chapter?.ref.url == ref.url else { return }
            here = max(0, now)  // the title counts as the first paragraph
            if !listening { remember() }
        }
        .sheet(isPresented: $showDisplay) {
            Form { DisplayControls() }.formStyle(.grouped).tint(.jade)
                .preferredColorScheme(appearance.scheme)
                .presentationDetents([.medium, .large])
                .frame(minHeight: 340)
        }
    }

    // MARK: Parts

    private var topBar: some View {
        HStack(spacing: 4) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Close")
            VStack(spacing: 1) {
                Text(novel.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(ref.title).font(.caption).opacity(0.65).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            Button {
                showDisplay = true
            } label: {
                Image(systemName: "textformat.size").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Text size and appearance")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder private var content: some View {
        if let problem {
            ProblemView(message: problem) { attempt += 1 }
        } else if let chapter {
            text(chapter)
        } else {
            ProgressView("Loading the chapter…")
        }
    }

    private func text(_ chapter: Chapter) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: size * 0.85) {
                    readerText(chapter.ref.title, Chapter.titleIndex, font.font(size * 1.35).bold())
                        .padding(.vertical, 10).padding(.horizontal, 10)
                        .id(Chapter.titleIndex)
                    ForEach(Array(chapter.paragraphs.enumerated()), id: \.offset) { index, text in
                        paragraph(text, index).id(index)
                    }
                    end(of: chapter)
                }
                .scrollTargetLayout()
                .padding(.horizontal, 12)
                .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : .leftToRight)
            }
            .scrollPosition(id: $topParagraph, anchor: .top)
            .onGeometryChange(for: Double.self) {
                $0.size.height
            } action: {
                heights.page = $0
            }
            .onScrollPhaseChange { old, new in
                if new != .idle, !listening { scrolledByHand = true }  // only the voice moves the page by itself
                if old == .interacting || new == .interacting { lastScroll = Date() }
            }
            .onAppear { place(scroll) }
            .onChange(of: chapter.ref.url) { place(scroll) }
            // Text reflows when its size or font changes; keep the same place on screen.
            .onChange(of: "\(size) \(spacing) \(font.rawValue)") { place(scroll) }
            .onChange(of: spoken) { _, now in
                // Leave the page alone for a while after the reader scrolls by hand.
                guard let now, Date().timeIntervalSince(lastScroll) > 6 else { return }
                withAnimation(.easeInOut(duration: 0.4)) { show(now, scroll) }
            }
        }
    }

    private func paragraph(_ text: String, _ index: Int) -> some View {
        readerText(text, index, font.font(size))
            .lineSpacing(size * spacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .onGeometryChange(for: Double.self) {
                $0.size.height
            } action: {
                heights.paragraphs[index] = $0
            }
            .background(
                Color.jade.opacity(spoken?.paragraph == index ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 8)
            )
            .contentShape(Rectangle())
            // Tapping the paragraph being read does nothing, so a stray touch can't lose the place.
            .onTapGesture {
                if listening, spoken?.paragraph != index { player.jump(toParagraph: index) }
            }
            .contextMenu {
                Button("Listen from here", systemImage: "headphones") { listen(from: index) }
            }
    }

    private func readerText(_ text: String, _ paragraph: Int, _ font: Font) -> some View {
        ReaderText(text: text, spoken: spoken?.paragraph == paragraph ? spoken?.range : nil, font: font).equatable()
    }

    @ViewBuilder private func end(of chapter: Chapter) -> some View {
        if let next = chapter.next {
            Button {
                move(1)
            } label: {
                Text("Next: \(next.title)").lineLimit(1).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered).controlSize(.large).padding(.vertical, 20)
        } else {
            Text(novel.isComplete ? "The end" : "This is the latest chapter")
                .opacity(0.6).frame(maxWidth: .infinity).padding(.vertical, 24)
        }
    }

    // MARK: Actions

    private func load() async {
        problem = nil
        player.getReady(for: novel)
        if let playing = player.track, player.isCurrent(ref) {
            chapter = playing.chapter
            return
        }
        if chapter?.ref.url == ref.url { return }
        chapter = nil
        do {
            let loaded = try await loader.chapter(ref, of: novel)
            try Task.checkCancellation()
            chapter = loaded
            ref = loaded.ref  // it may have got another title, and so another address, since the place was saved
            if !listening { remember() }
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Scrolls to the sentence being read, or to where the reader is.
    private func place(_ scroll: ScrollViewProxy) {
        (scrolledByHand, topParagraph) = (false, nil)
        let target = here > 0 ? here : Chapter.titleIndex
        DispatchQueue.main.async {
            if let spoken { show(spoken, scroll) } else { scroll.scrollTo(target, anchor: .top) }
        }
    }

    /// Scrolls so that the whole sentence can be seen. A paragraph that fits on the page stays where it is meanwhile.
    ///
    /// `scrollTo` puts a point of the paragraph at the same point of the page: its top at the top, its middle in the middle.
    private func show(_ sentence: SpeechSegment, _ scroll: ScrollViewProxy) {
        var point = 0.35
        if heights.paragraphs[sentence.paragraph, default: 0] > heights.page, let chapter,
            chapter.paragraphs.indices.contains(sentence.paragraph)
        {
            let others = (chapter.paragraphs[sentence.paragraph] as NSString).length - sentence.range.length
            point = Double(sentence.range.location) / Double(max(1, others))
        }
        scroll.scrollTo(sentence.paragraph, anchor: UnitPoint(x: 0.5, y: point))
    }

    /// Of the page and of the paragraphs on it. An object, so that measuring them doesn't draw everything again.
    private final class Heights {
        var page = 0.0
        var paragraphs: [Int: Double] = [:]
    }

    /// Turns the page when the player goes on to another chapter.
    private func follow(from old: URL?) {
        guard let playing = player.track, player.novel?.id == novel.id,
            old == ref.url || playing.chapter.ref.url == ref.url
        else { return }
        here = 0
        chapter = playing.chapter
        ref = playing.chapter.ref
    }

    private func listen(from paragraph: Int, offset: Int = 0) {
        player.play(novel, ref, paragraph: paragraph, offset: offset)
    }

    /// Saves the place, unless this novel is being read aloud: then the listener's place counts.
    private func remember() {
        if player.isRunning, player.novel?.id == novel.id { return }
        library.record(novel, ref, paragraph: here)
    }

    /// From the saved sentence if it is in this paragraph.
    private func listenHere() { listen(from: here, offset: library.offset(novel, ref, paragraph: here)) }

    /// The chapter after this one for a step of 1, or before it for -1, also if this one can't be loaded.
    private func neighbour(_ step: Int) -> ChapterRef? {
        guard let chapter else { return novel.chapter(step, from: ref) }
        return step < 0 ? chapter.previous : chapter.next
    }

    private func move(_ step: Int) {
        if listening { return player.changeChapter(step) }  // `follow` turns the page
        guard let target = neighbour(step) else { return }
        here = 0
        ref = target
    }
}

/// A paragraph or the title, with *words between stars* in italics. It is only drawn again when one of these values has
/// changed. In a long chapter there are hundreds, and to draw them all for every sentence would block the screen.
private struct ReaderText: View, Equatable {
    let text: String
    /// The sentence that is being read, if it is in here.
    let spoken: NSRange?
    let font: Font

    var body: some View { Text(styled).font(font) }

    private var styled: AttributedString {
        var out = AttributedString(text)
        if let spoken, let range = Range(spoken, in: text),
            let from = AttributedString.Index(range.lowerBound, within: out),
            let to = AttributedString.Index(range.upperBound, within: out)
        {
            out[from..<to].backgroundColor = Color.jade.opacity(0.32)
        }
        for found in text.matches(of: #/\*[^*\s][^*]*\*/#).reversed() {
            guard let from = AttributedString.Index(found.range.lowerBound, within: out),
                let to = AttributedString.Index(found.range.upperBound, within: out)
            else { continue }
            out[from..<to].inlinePresentationIntent = .emphasized
            out.characters.remove(at: out.index(beforeCharacter: to))
            out.characters.remove(at: from)
        }
        return out
    }
}
