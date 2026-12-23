import Foundation

extension NSRegularExpression {
    private static let known = NSCache<NSString, NSRegularExpression>()

    /// A pattern is only compiled once, because that often takes longer than looking for it.
    static func compiled(_ pattern: String, _ options: Options = .caseInsensitive) -> NSRegularExpression {
        let key = "\(options.rawValue) \(pattern)" as NSString
        if let known = known.object(forKey: key) { return known }
        let made = try! NSRegularExpression(pattern: pattern, options: options)
        known.setObject(made, forKey: key)
        return made
    }
}
