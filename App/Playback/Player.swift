import AVFoundation
import Combine
import Observation

/// Reads a novel aloud, sentence by sentence, and goes on into the next chapter by itself. Start reading at `listen`.
///
/// Every sentence is a small audio file in an `AVQueuePlayer`. Two tasks have these files made by `SpeechAudio`:
/// - The *feeder* asks for the sentences that are needed next, and keeps a few of them in the queue.
/// - The *prefetcher* has the narrator make the rest of the chapter, and then the whole next one. So listening goes on
///   without a connection, and nothing has to be made in a hurry. The iPhone's own voices only make what is needed next.
@MainActor @Observable
final class Player {
    enum Status: Equatable {
        case idle, loading, playing, paused, finished
        case failed(String)
    }

    private(set) var status: Status = .idle {
        didSet {
            updateKeepAwake()
            if oldValue == .playing, status != .playing { onPause?() }
        }
    }
    private(set) var novel: Novel?
    private(set) var track: Track?
    /// The sentence that is being read, in `track.segments`.
    private(set) var segmentIndex = 0
    /// The chapter that the listener waits for, until it is loaded. If that fails, `resume` tries it again.
    private(set) var wanted: Wanted?
    struct Wanted {
        var chapter: ChapterRef
        /// Where to begin in it.
        var position: (Track) -> Int
    }
    /// How far the prefetcher has come: in which chapter, and how much of it is ready, from 0 to 1.
    private var ready: (chapter: URL, part: Double)?
    /// How fast it reads; 1 is the voice's own pace.
    var rate: Float {
        didSet {
            UserDefaults.standard.set(rate, forKey: "rate")
            queue.defaultRate = rate
            if status == .playing { queue.rate = rate }
            nowPlaying.update(self)
        }
    }
    /// Whether the narrator reads the novels that are in its language. Otherwise the iPhone's own voice does.
    var usesNarrator: Bool {
        didSet {
            guard usesNarrator != oldValue else { return }
            UserDefaults.standard.set(usesNarrator, forKey: "narrator")
            changeVoice()
        }
    }

    /// Called whenever the listening position moves.
    var onProgress: ((Novel, ChapterRef, _ paragraph: Int, _ offset: Int) -> Void)?
    /// Called when it stops, for whatever reason. Behind a locked screen, iOS may not let the app do anything after that.
    var onPause: (() -> Void)?

    static let rates: [Float] = [0.75, 1, 1.25, 1.5, 1.75, 2, 2.5]
    /// How many sentences wait in the queue.
    private static let queueLength = 8

    private(set) var queue = AVQueuePlayer()
    private var queueWatcher: AnyCancellable?
    private let audio: SpeechAudio
    private let loader: NovelLoader
    private let nowPlaying = NowPlaying()
    private let audioSession = AudioSession()
    private let keepAwake = KeepAwake()
    private var watchers: Set<AnyCancellable> = []

    /// Which sentences the items in the queue are.
    private var slots: [ObjectIdentifier: Slot] = [:]
    private struct Slot {
        var item: AVPlayerItem
        var track: Track
        var index: Int
    }

    private var feeder: Task<Void, Never>?
    /// What the feeder is doing. The listener only notices when the queue has run dry, see `itemChanged`.
    private var feeding = Feeding.sentences
    private enum Feeding {
        case sentences
        /// It loads the next chapter. The end of this one is still in the queue.
        case nextChapter(ChapterRef)
        /// Everything until the end of the novel is in the queue.
        case done
        /// - Parameter nextChapter: if it was this that couldn't be loaded.
        case failed(String, nextChapter: ChapterRef?)
    }

    private var prefetcher: Task<Void, Never>?
    /// The prefetcher still has something to do.
    private var prefetching = false { didSet { updateKeepAwake() } }

    init(audio: SpeechAudio = .shared, loader: NovelLoader = .shared) {
        self.audio = audio
        self.loader = loader
        let saved = UserDefaults.standard.float(forKey: "rate")
        rate = saved > 0 ? saved : 1
        usesNarrator = UserDefaults.standard.object(forKey: "narrator") as? Bool ?? true
        connectQueue()
        NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.queue.advanceToNextItem() } }
            .store(in: &watchers)
        nowPlaying.connect(self)
        audioSession.watch(for: self)
    }

    private func connectQueue() {
        queue.actionAtItemEnd = .advance
        queue.automaticallyWaitsToMinimizeStalling = false
        queue.defaultRate = rate
        queueWatcher = queue.publisher(for: \.currentItem)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.itemChanged() } }
    }

    var isRunning: Bool { status == .playing || status == .loading }
    /// The sentence that is being read.
    var segment: SpeechSegment? {
        guard let track, track.segments.indices.contains(segmentIndex) else { return nil }
        return track.segments[segmentIndex]
    }
    /// Whether the player is in this chapter, also while it is paused.
    func isCurrent(_ ref: ChapterRef) -> Bool { track?.chapter.ref.url == ref.url }
    /// The chapter that is being read, or that the listener waits for.
    var chapter: ChapterRef? { wanted?.chapter ?? track?.chapter.ref }
    /// The chapter after that one for a step of 1, or before it for -1.
    func neighbour(_ step: Int) -> ChapterRef? {
        if let wanted { return novel?.chapter(step, from: wanted.chapter) }
        return step < 0 ? track?.chapter.previous : track?.chapter.next
    }

    // MARK: Controls

    /// A tap on Listen: reads from this place, or just goes on if it is in this chapter already.
    func listen(from target: ReaderTarget) {
        if isCurrent(target.ref), wanted == nil, novel == target.novel {
            if !isRunning { resume() }
        } else {
            play(target.novel, target.ref, paragraph: target.paragraph, offset: target.offset)
        }
    }

    /// - Parameter offset: where the sentence starts in that paragraph; 0 is its first sentence.
    func play(_ novel: Novel, _ ref: ChapterRef, paragraph: Int = 0, offset: Int = 0) {
        if novel != self.novel { track = nil }  // it belongs to another novel, or to one without the newest chapters
        self.novel = novel
        nowPlaying.loadArtwork(novel.cover, for: self)
        start(ref, "listen from paragraph \(paragraph)+\(offset)") {
            $0.index(ofParagraph: paragraph, offset: offset)
        }
    }

    /// Called when a chapter is opened, so that listening can start at once.
    func getReady(for novel: Novel) {
        if voice(for: novel) == .narrator { Task { await Narrator.shared.getReady() } }
    }

    private func voice(for novel: Novel) -> Voice {
        usesNarrator ? Voice(for: novel.language) : .system(novel.language)
    }

    /// Reads on from the same sentence with the new voice, or does so later if paused.
    private func changeVoice() {
        if isRunning { return startAgain("another voice") }
        if status == .paused { cancelEverything() }  // `resume` starts again
    }

    /// From where the listener is, or wants to be.
    private func startAgain(_ why: String) {
        if let wanted { start(wanted.chapter, why, at: wanted.position) } else { jump(to: segmentIndex, why: why) }
    }

    /// The listener has asked for changes in the texts. Unless it is reading, the player forgets the one it has, and
    /// `resume` loads it again.
    func forgetText() {
        guard !isRunning, let track, let segment else { return }
        let (paragraph, offset) = status == .finished ? (0, 0) : (segment.paragraph, segment.range.location)
        cancelEverything()
        if wanted == nil {
            wanted = Wanted(chapter: track.chapter.ref) { $0.index(ofParagraph: paragraph, offset: offset) }
        }
        self.track = nil
        if status == .finished { status = .paused }
    }

    func toggle() { isRunning ? pause() : resume() }

    func pause(_ why: String = "button") {
        EventLog.shared.add("pause (\(why)) \(logPosition)")
        resumesAfterInterruption = false
        queue.pause()
        if isRunning { status = .paused }
        nowPlaying.update(self)
    }

    func resume() {
        guard status != .loading else { return }  // the sound will come
        EventLog.shared.add("resume \(logPosition), status \(status), sound ready: \(queue.currentItem != nil)")
        resumesAfterInterruption = false
        if status == .finished { return jump(to: 0, why: "chapter again") }
        guard wanted == nil, queue.currentItem != nil else { return startAgain("resume") }
        audioSession.activate()
        queue.playImmediately(atRate: rate)
        status = .playing
        nowPlaying.update(self)
    }

    func jump(to index: Int, why: String = #function) {
        guard let track else { return }
        let index = max(0, min(index, track.segments.count - 1))
        segmentIndex = index
        start(track.chapter.ref, why) { _ in index }
    }

    func jump(toParagraph paragraph: Int) {
        guard let track else { return }
        jump(to: track.index(ofParagraph: paragraph), why: "tapped paragraph \(paragraph)")
    }

    func skipSentence(_ step: Int) {
        guard let track, step < 0 || wanted == nil else { return }  // `track` isn't the chapter that will come
        let target = segmentIndex + step
        if target >= track.segments.count { changeChapter(1) } else { jump(to: target) }
    }

    /// Where a button has left a chapter. The other button leads back there.
    private var departure: (chapter: URL, sentence: Int)?

    func changeChapter(_ step: Int) {
        let target = neighbour(step)
        // "Previous" first goes back to the start of the chapter, as music players do.
        if step < 0, wanted == nil, segmentIndex > 2 || target == nil { return jump(to: 0) }
        guard let target else { return }
        let sentence = departure?.chapter == target.url ? departure?.sentence : nil
        if wanted == nil, let track { departure = (track.chapter.ref.url, segmentIndex) }
        start(target, "chapter \(step)") { _ in sentence ?? 0 }
    }

    /// Goes to a moment of the chapter, as the slider on the lock screen asks for.
    func seek(toSeconds target: Double) {
        guard let track else { return }
        EventLog.shared.add("seek to \(Int(target)) s from \(Int(elapsedSeconds)) s \(logPosition)")
        var index = 0
        var left = max(0, target)
        while index < track.segments.count - 1, left >= seconds(track.segments[index]) {
            left -= seconds(track.segments[index])
            index += 1
        }
        // Within the sentence being read, move inside it instead of starting it again.
        if index == segmentIndex, status != .loading, let item = queue.currentItem {
            item.seek(to: CMTime(seconds: left, preferredTimescale: 600)) { [weak self] _ in
                Task { @MainActor in if let self { self.nowPlaying.update(self) } }
            }
        } else {
            let wasRunning = isRunning
            jump(to: index, why: "seek")
            if !wasRunning { pause("still") }
        }
    }

    func stop() {
        cancelEverything()
        wanted = nil
        track = nil
        novel = nil
        status = .idle
        audioSession.deactivate()
        nowPlaying.clear()
    }

    // MARK: Interruptions

    private var resumesAfterInterruption = false

    /// A phone call, Siri or an alarm. A second one may come before the first one ends.
    func interruptionBegan() {
        let resumes = isRunning || resumesAfterInterruption
        pause("interruption")
        resumesAfterInterruption = resumes  // unless the listener presses pause meanwhile, or pulls out the headphones
    }

    /// - Parameter shouldResume: false if the listener has started something else, such as music.
    func interruptionEnded(shouldResume: Bool) {
        if resumesAfterInterruption, shouldResume { resume() }
        resumesAfterInterruption = false
    }

    /// iOS has restarted its sound service, which is rare. Whatever was made with the old one stays silent.
    func soundServiceRestarted() {
        cancelEverything()
        queue = AVQueuePlayer()
        connectQueue()
        keepAwake.soundServiceRestarted()
        if isRunning { startAgain("new sound service") }  // otherwise `resume` does it
    }

    private func cancelEverything() {
        feeder?.cancel()
        prefetcher?.cancel()
        prefetching = false
        queue.pause()
        queue.removeAllItems()
        slots = [:]
    }

    /// For the event log.
    var logPosition: String {
        "chapter \(track?.chapter.ref.number ?? 0) sentence \(segmentIndex) "
            + "second \(String(format: "%.1f", queue.currentTime().seconds)), rate \(queue.rate)"
    }

    // MARK: Position within the chapter, in seconds at normal speed

    /// How many letters this voice has read so far, and in how many seconds. It starts with a guess.
    private var pace = Pace()
    private struct Pace { var voice: Voice?, letters = 1500.0, seconds = 100.0 }
    /// About how long a sentence takes to read.
    private func seconds(_ segment: SpeechSegment) -> Double {
        Double(segment.speech.count) * pace.seconds / pace.letters
    }
    var chapterSeconds: Double { track?.segments.reduce(0) { $0 + seconds($1) } ?? 0 }
    var elapsedSeconds: Double {
        guard let track, let segment else { return 0 }
        let before = track.segments.prefix(segmentIndex).reduce(0) { $0 + seconds($1) }
        let inside = queue.currentItem?.currentTime().seconds ?? 0
        return before + min(inside.isFinite ? inside : 0, seconds(segment))
    }
    /// From 0 to 1.
    var fraction: Double {
        guard let count = track?.segments.count, count > 1 else { return 0 }
        return Double(segmentIndex) / Double(count - 1)
    }

    /// How much of this chapter has its audio ready, counted from where listening started, from 0 to 1.
    var readyPart: Double {
        guard let ready, let chapter = track?.chapter else { return 0 }
        if ready.chapter == chapter.ref.url { return ready.part }
        // The prefetcher only turns to the next chapter when this one is complete.
        return ready.chapter == chapter.next?.url ? 1 : 0
    }

    // MARK: Making the audio

    private func start(_ ref: ChapterRef, _ why: String, at position: @escaping (Track) -> Int) {
        guard let novel else { return }
        EventLog.shared.add("START (\(why)), was at \(logPosition)")
        cancelEverything()
        wanted = Wanted(chapter: ref, position: position)
        feeding = .sentences
        audioSession.activate()
        status = .loading
        prefetching = true  // it begins when the chapter is loaded
        let voice = voice(for: novel)
        if pace.voice != voice { pace = Pace(voice: voice) }
        feeder = Task {
            do {
                try await feed(ref, novel, voice, at: position)
                feeding = .done
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                let next: ChapterRef? = if case .nextChapter(let chapter) = feeding { chapter } else { nil }
                feeding = .failed(error.localizedDescription, nextChapter: next)
            }
            itemChanged()
        }
    }

    /// Puts one sentence after another into the queue, until the end of the novel.
    private func feed(_ ref: ChapterRef, _ novel: Novel, _ voice: Voice, at position: (Track) -> Int) async throws {
        var track: Track
        if let loaded = self.track, loaded.chapter.ref.url == ref.url {
            track = loaded
        } else {
            track = Track(try await loader.chapter(ref, of: novel))
            try Task.checkCancellation()
        }
        wanted = nil
        var start = max(0, min(position(track), track.segments.count - 1))
        moveTo(track, start)
        var failures = 0
        while true {
            prefetch(track, from: start, novel, voice)
            for index in start..<track.segments.count {
                while queue.items().count >= Self.queueLength {
                    try await Task.sleep(for: .milliseconds(300))
                    playIfNeeded()
                }
                do {
                    let file = try await audio.file(for: track.segments[index].speech, voice: voice)
                    try Task.checkCancellation()
                    enqueue(file, track, index)
                    failures = 0
                } catch {
                    try Task.checkCancellation()
                    EventLog.shared.add("no sound for sentence \(index): \(error)")
                    // A sentence that no voice can read is skipped. If it goes on like that, something else is wrong.
                    failures += 1
                    if failures == 5 { throw NoSound() }
                }
            }
            guard let next = track.chapter.next else { return }
            feeding = .nextChapter(next)
            track = Track(try await load(next, novel))
            try Task.checkCancellation()
            feeding = .sentences
            start = 0
            if wanted != nil {  // the listener waits for it already, see `itemChanged`
                wanted = nil
                moveTo(track, 0)
            }
            await audio.trimCache()
        }
    }

    private struct NoSound: LocalizedError {
        let errorDescription: String? = "No sound could be made. Is there space left on the iPhone?"
    }

    /// For the chapters after the first one. Keeps trying for about a minute, since a phone in a pocket often loses signal
    /// briefly, and nobody is waiting yet.
    private func load(_ ref: ChapterRef, _ novel: Novel) async throws -> Chapter {
        for wait in [3.0, 10, 25] {
            do {
                return try await loader.chapter(ref, of: novel)
            } catch FetchError.offline, FetchError.noAnswer, FetchError.badResponse {
                try await Task.sleep(for: .seconds(wait))
            }
        }
        return try await loader.chapter(ref, of: novel)
    }

    /// Has the narrator make the rest of this chapter, and then all of the next one, also while paused. The iPhone's
    /// voices only make what is needed next, so for them it just loads the texts.
    private func prefetch(_ track: Track, from index: Int, _ novel: Novel, _ voice: Voice) {
        prefetcher?.cancel()
        prefetching = true
        prefetcher = Task(priority: .utility) {
            async let next = loadNext(after: track, novel)
            if voice == .narrator {
                await makeAll(track, from: index) { ready = (track.chapter.ref.url, $0) }
            }
            if let next = await next {
                async let later: Void = loader.loadAhead(from: next.chapter.ref, of: novel)
                if voice == .narrator { await makeAll(next, from: 0) { _ in } }
                await later
            }
            if !Task.isCancelled { prefetching = false }
        }
    }

    private func loadNext(after track: Track, _ novel: Novel) async -> Track? {
        guard let next = track.chapter.next else { return nil }
        return (try? await load(next, novel)).map(Track.init)
    }

    /// Two sentences at a time, so that the next one is always waiting when the narrator has finished one.
    /// - Parameter progress: told how much of the chapter is ready.
    private func makeAll(_ track: Track, from index: Int, progress: (Double) -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            var left = track.segments.dropFirst(index)
            func makeNext() {
                guard !Task.isCancelled, let segment = left.popFirst() else { return }
                group.addTask { [audio] in
                    _ = try? await audio.file(for: segment.speech, voice: .narrator, later: true)
                }
            }
            makeNext()
            makeNext()
            var made = index
            while await group.next() != nil, !Task.isCancelled {
                made += 1
                progress(Double(made) / Double(track.segments.count))
                makeNext()
            }
        }
    }

    // MARK: Playing it

    private func enqueue(_ file: URL, _ track: Track, _ index: Int) {
        let item = AVPlayerItem(url: file)
        item.audioTimePitchAlgorithm = .timeDomain  // keeps the voice natural at other speeds
        if let sound = try? AVAudioFile(forReading: file) {
            pace.letters += Double(track.segments[index].speech.count)
            pace.seconds += Double(sound.length) / sound.processingFormat.sampleRate
        }
        slots[ObjectIdentifier(item)] = Slot(item: item, track: track, index: index)
        queue.insert(item, after: nil)
        playIfNeeded()
    }

    /// Makes sure that sound is really coming out. `timeControlStatus` can still say "playing" just after the queue was
    /// stopped and refilled, so this looks at the actual rate.
    private func playIfNeeded() {
        if isRunning, queue.currentItem != nil, queue.rate == 0 { queue.playImmediately(atRate: rate) }
    }

    /// The queue has gone on to the next sentence, or has run dry.
    private func itemChanged() {
        if let item = queue.currentItem, let slot = slots[ObjectIdentifier(item)] {
            let queued = Set(queue.items().map(ObjectIdentifier.init))
            slots = slots.filter { queued.contains($0.key) }
            moveTo(slot.track, slot.index)
            if isRunning {
                status = .playing
                playIfNeeded()
            }
        } else if isRunning {
            switch feeding {
            case .sentences: status = .loading
            case .nextChapter(let chapter):
                wanted = Wanted(chapter: chapter) { _ in 0 }
                status = .loading
            case .done: status = .finished
            case .failed(let message, let chapter):
                if let chapter { wanted = Wanted(chapter: chapter) { _ in 0 } }
                fail(message)
            }
        }
        nowPlaying.update(self)
    }

    /// The listener is at this sentence now.
    private func moveTo(_ track: Track, _ index: Int) {
        if self.track != track { self.track = track }
        if segmentIndex != index { segmentIndex = index }
        EventLog.shared.add(
            "chapter \(track.chapter.ref.number) sentence \(index)/\(track.segments.count), rate \(queue.rate)")
        guard let novel else { return }
        if let segment, segment.paragraph != Chapter.titleIndex {
            onProgress?(novel, track.chapter.ref, segment.paragraph, segment.range.location)
        } else {
            onProgress?(novel, track.chapter.ref, 0, 0)
        }
    }

    private func fail(_ message: String) {
        EventLog.shared.add("FAILED: \(message)")
        status = .failed(message)
        prefetching = false
    }

    private func updateKeepAwake() {
        keepAwake.update(gap: status == .loading, working: prefetching && status != .playing)
    }
}
