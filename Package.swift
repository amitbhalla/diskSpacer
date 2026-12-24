// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "diskSpacer",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "DiskCore", swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("BareSlashRegexLiterals")]),
        .executableTarget(name: "diskSpacer", dependencies: ["DiskCore"], swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("BareSlashRegexLiterals")]),
        .executableTarget(name: "dscli", dependencies: ["DiskCore"], swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("BareSlashRegexLiterals")]),
        .testTarget(name: "DiskCoreTests", dependencies: ["DiskCore"], swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("BareSlashRegexLiterals")]),
        .testTarget(name: "AppTests", dependencies: ["diskSpacer", "DiskCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
