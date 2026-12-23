// swift-tools-version: 6.0
// Builds the same source files as the iPhone app as a small Mac app, for testing.
// The iPhone app itself is built from Tomelark.xcodeproj.
//
// Both are in Swift 5 mode. Swift 6 also checks threads while the app runs, so somebody would have to try that on an iPhone.
import PackageDescription

let package = Package(
    name: "Tomelark",
    platforms: [.macOS(.v15), .iOS(.v18)],
    targets: [
        .executableTarget(
            name: "Tomelark",
            path: "App",
            exclude: ["Assets.xcassets", "PrivacyInfo.xcprivacy", "Voice/Model"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "TomelarkTests",
            dependencies: ["Tomelark"],
            path: "Tests",
            exclude: ["Fixtures"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
