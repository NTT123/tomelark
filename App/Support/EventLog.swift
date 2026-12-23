import Foundation

/// The latest playback events, kept on the phone to explain problems that only happen there.
/// It holds times, sentence numbers and system events, never the text, and is never sent anywhere.
///
/// To read it, connect the phone to a Mac with Xcode. `xcrun devicectl list devices` shows the name of the phone, and the ID
/// of the app is com.example.tomelark followed by the ID of your team, unless you changed Config.xcconfig:
///
///     xcrun devicectl device copy from --device NAME --domain-type appDataContainer --domain-identifier APP_ID \
///         --source Library/Caches/Tomelark/Log/events.txt --destination .
final class EventLog: @unchecked Sendable {
    static let shared = EventLog(file: Disk.folder("Log").appending(path: "events.txt"))

    private let file: URL
    private let limit: Int
    private let queue = DispatchQueue(label: "EventLog", qos: .utility)
    private var lines: [String]

    init(file: URL, limit: Int = 800) {
        self.file = file
        self.limit = limit
        lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    func add(_ event: String) {
        let line =
            Date().formatted(
                Date.ISO8601FormatStyle(timeZone: .current).month().day().time(includingFractionalSeconds: true)) + " "
            + event
        queue.async { [self] in
            lines.append(line)
            if lines.count > limit { lines.removeFirst(lines.count - limit) }
            try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
    }

    /// Everything logged so far, once it has been written.
    var text: String { queue.sync { lines.joined(separator: "\n") } }
}
