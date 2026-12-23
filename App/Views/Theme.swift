import SwiftUI

/// The colours of the reader.
enum Appearance: String, CaseIterable, Identifiable {
    case auto, light, sepia, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: "Automatic"
        case .light: "Light"
        case .sepia: "Sepia"
        case .dark: "Dark"
        }
    }
    var scheme: ColorScheme? {
        switch self {
        case .auto: nil
        case .light, .sepia: .light
        case .dark: .dark
        }
    }
    /// Behind the text
    func page(_ scheme: ColorScheme) -> Color {
        if self == .sepia { return Color(red: 0.96, green: 0.925, blue: 0.85) }
        return scheme == .dark
            ? Color(red: 0.07, green: 0.075, blue: 0.08) : Color(red: 0.995, green: 0.995, blue: 0.985)
    }
    func ink(_ scheme: ColorScheme) -> Color {
        if self == .sepia { return Color(red: 0.24, green: 0.19, blue: 0.13) }
        return scheme == .dark ? Color(red: 0.84, green: 0.83, blue: 0.80) : Color(red: 0.12, green: 0.12, blue: 0.13)
    }
}

enum ReaderFont: String, CaseIterable, Identifiable {
    case system, newYork, georgia, times, avenir, verdana
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "San Francisco"
        case .newYork: "New York"
        case .georgia: "Georgia"
        case .times: "Times New Roman"
        case .avenir: "Avenir Next"
        case .verdana: "Verdana"
        }
    }
    func font(_ size: Double) -> Font {
        switch self {
        case .system: .system(size: size)
        case .newYork: .system(size: size, design: .serif)
        case .georgia: .custom("Georgia", fixedSize: size)
        case .times: .custom("Times New Roman", fixedSize: size)
        case .avenir: .custom("Avenir Next", fixedSize: size)
        case .verdana: .custom("Verdana", fixedSize: size)
        }
    }
}

/// The names of what is saved with `@AppStorage`.
enum Pref {
    static let appearance = "appearance", font = "font", size = "fontSize", spacing = "lineSpacing"
    static let sizes = 14.0...32.0
}

extension Color {
    /// The app's colour. AccentColor in Assets.xcassets has to be the same.
    static let jade = Color(red: 0.13, green: 0.56, blue: 0.45)
}
