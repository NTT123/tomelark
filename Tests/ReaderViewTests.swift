import AppKit
import SwiftUI
import Testing

@testable import Tomelark

/// On GitHub's Macs with macOS 26, SwiftUI hears of the trackpad and of the wheel, but not of `pageUp`, which these
/// tests use.
private let canScroll =
    ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == nil
    || ProcessInfo.processInfo.operatingSystemVersion.majorVersion != 26

/// The reader in a window that nobody sees, because it is outside the screen.
@MainActor
@Suite(
    .serialized, .enabled(if: CGDisplayIsAsleep(CGMainDisplayID()) == 0, "pages only move while the Mac's screen is on")
)
struct ReaderViewTests {
    /// A novel with one chapter, a player without sound, and a library.
    private struct Place {
        let novel: Novel
        let player: Player
        let library: Library
        let loader: NovelLoader

        @MainActor init(_ paragraphs: [String]) async throws {
            let list = #"[{"folder": "a", "title": "A", "language": "fr", "chapters": ["Chapter 1"]}]"#
            let folder = try folder(with: ["index.json": list, "a/01.md": paragraphs.joined(separator: "\n\n")])
            loader = NovelLoader(address: folder, copies: temporaryFolder())
            novel = try await loader.novels()[0]
            player = Player(audio: silentAudio(2), loader: loader)
            library = Library(file: temporaryFolder().appending(path: "library.json"))
        }

        @MainActor func openReader() -> NSWindow {
            let window = NSWindow(
                contentRect: NSRect(x: -4000, y: -4000, width: 390, height: 700), styleMask: .borderless,
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            let target = ReaderTarget(novel: novel, ref: novel.chapters[0], saved: library.progress(novel))
            window.contentView = NSHostingView(
                rootView: ReaderView(target: target, loader: loader).environment(player).environment(library))
            window.orderBack(nil)
            return window
        }
    }

    /// In a paragraph that is much longer than the page, the sentence being read must still be on the page.
    @Test func keepsTheSentenceInView() async throws {
        let sentences = (1...60).map { "This is sentence \($0) of a paragraph that is much too long for one page." }
        let place = try await Place(["A short paragraph.", sentences.joined(separator: " ")])
        let player = place.player
        defer { player.stop() }
        player.play(place.novel, place.novel.chapters[0])
        try await wait("plays") { player.status == .playing }
        let window = place.openReader()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))

        let last = try #require(player.track?.segments.count) - 1
        for index in [2, last / 3, last / 2, last - 1, last] {
            player.jump(to: index)
            try await wait("plays sentence \(index)") { player.status == .playing }
            player.pause()
            try await Task.sleep(for: .milliseconds(700))  // while the page moves
            let part = try markedPart(of: #require(window.contentView))
            #expect(part > 0.02 && player.segmentIndex == index, "sentence \(index): \(part) of the page is marked")
        }
    }

    /// Listening starts at the saved place, also if that is so near the end of the chapter that the page can't show it at
    /// the top. After somebody has scrolled, it starts at the top of the page.
    @Test(arguments: [(15, false), (38, false)] + (canScroll ? [(38, true)] : []))
    func listensFromThePlaceOnThePage(saved: Int, scrolls: Bool) async throws {
        let place = try await Place((1...40).map { "Paragraph \($0) is one of many, and stands alone here." })
        let (player, library) = (place.player, place.library)
        defer { player.stop() }
        library.record(place.novel, place.novel.chapters[0], paragraph: saved)
        let window = place.openReader()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(700))
        if scrolls {
            try #require(window.contentView.flatMap(scrollView)).pageUp(nil)
            try await wait("remembers the new place") { library.progress(place.novel)!.paragraph < saved }
        }
        let paragraph = library.progress(place.novel)!.paragraph
        #expect(scrolls || paragraph == saved)
        try click(NSPoint(x: 195, y: 34), in: window)  // the button to listen
        try await wait("plays") { player.status == .playing }
        #expect(player.segment?.paragraph == paragraph)
    }

    // MARK: Helpers

    private func scrollView(in view: NSView) -> NSScrollView? {
        view as? NSScrollView ?? view.subviews.lazy.compactMap(scrollView).first
    }

    private func click(_ point: NSPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            window.sendEvent(try #require(event))
        }
    }

    /// How much of a view has the pale green behind the sentence that is being read.
    private func markedPart(of view: NSView) throws -> Double {
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        var marked = 0
        var all = 0
        for x in stride(from: 0, to: picture.pixelsWide, by: 5) {
            for y in stride(from: 0, to: picture.pixelsHigh, by: 5) {
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                all += 1
                if (0.1..<0.25).contains(color.greenComponent - color.redComponent) { marked += 1 }
            }
        }
        return Double(marked) / Double(all)
    }
}
