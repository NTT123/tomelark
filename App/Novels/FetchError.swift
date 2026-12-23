import Foundation

/// Why a novel or a chapter can't be shown, in words for the reader, or for whoever made the folder with the novels.
enum FetchError: LocalizedError {
    case offline
    /// The server doesn't answer, or there is none of this name.
    case noAnswer(String)
    case notFound(URL)
    case badResponse(Int)
    case notEncrypted
    case unreadable, copyrighted
    // Mistakes in a folder of one's own
    case badAddress(String)
    case noList(URL)
    case badList(DecodingError)
    case badLanguage(String)
    case notUTF8(String)
    case noChapters

    /// What went wrong while loading an address.
    init(_ error: Error, _ url: URL) {
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: self = .offline
        case .appTransportSecurityRequiresSecureConnection: self = .notEncrypted
        case .fileDoesNotExist: self = .notFound(url)
        default: self = .noAnswer(url.host() ?? url.path())
        }
    }

    var errorDescription: String? {
        switch self {
        case .offline: "No connection. Check the network and try again."
        case .noAnswer(let host): "No answer from \(host). Try again later, or check the address."
        case .notFound(let url): "There is nothing at \(url.absoluteString)"
        case .badResponse(let code): "The website has a problem (code \(code)). Try again later."
        case .notEncrypted: "The iPhone only loads addresses that start with https."
        case .unreadable: "This page can't be read."
        case .copyrighted: "This text isn't free to share, so the app doesn't open it."
        case .badAddress(let typed): "“\(typed)” isn't the address of a folder on the web. Change it in the settings."
        case .noList(let folder):
            "There is no file index.json in \(folder.isFileURL ? folder.path : folder.absoluteString), or the folder "
                + "isn't public."
        case .badList(let mistake): "The file index.json has a mistake. \(Self.explain(mistake))"
        case .badLanguage(let code):
            "The file index.json has a mistake. “\(code)” isn't the code of a language, such as en-US."
        case .notUTF8(let file): "The app can't read the letters in \(file). Save it as UTF-8."
        case .noChapters: "This novel has no chapters yet."
        }
    }

    /// Where the mistake is, for whoever wrote the file.
    private static func explain(_ mistake: DecodingError) -> String {
        switch mistake {
        case .keyNotFound(let key, let context): "\(novel(context)) has no \"\(key.stringValue)\"."
        case .typeMismatch(_, let context) where context.codingPath.isEmpty: "The novels have to be between [ and ]."
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            novel(context) + ": look at \"\(context.codingPath.last { $0.intValue == nil }?.stringValue ?? "{")\"."
        case .dataCorrupted(let context):
            (context.underlyingError as NSError?)?.userInfo["NSDebugDescription"] as? String ?? context.debugDescription
        @unknown default: mistake.localizedDescription
        }
    }

    private static func novel(_ context: DecodingError.Context) -> String {
        "Novel \((context.codingPath.first?.intValue ?? 0) + 1)"
    }
}
