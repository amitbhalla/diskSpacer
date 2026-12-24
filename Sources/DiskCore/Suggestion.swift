import Foundation

public enum Tier: String, Codable, Sendable { case safe, review }

public struct Check: Sendable, Hashable {
    public enum State: Sendable { case pass, caution }
    public let state: State
    public let text: String
    static func pass(_ t: String) -> Check { Check(state: .pass, text: t) }
    static func caution(_ t: String) -> Check { Check(state: .caution, text: t) }
}

public enum Category: String, CaseIterable, Sendable {
    case packages = "Installed packages"
    case builds = "Build files"
    case caches = "Download & tool caches"
    case video = "Video & render files"
    case models = "AI models"
    case git = "Git history"
    case devices = "Xcode devices & simulators"
    case leftovers = "Installers & leftovers"
}

public struct Suggestion: Identifiable, Sendable {
    public enum Action: Sendable, Equatable { case trash, gitCompact, gitTrim }
    public var id: String
    public var paths: [String]
    public var rule: String
    public var category: Category
    public var title: String
    public var location: String
    public var tier: Tier
    /// One sentence: what this is.
    public var what: String
    /// How to get it back.
    public var restore: String
    public var command: String?
    public var checks: [Check]
    public var alloc: Int64
    public var reclaim: Int64
    public var lastUsed: Int32
    public var action: Action = .trash
    /// Set for Python environments: the folder whose requirements file could be generated.
    public var canWriteRequirements = false
    /// Package archives that are needed to prove every file, but are not on this Mac.
    public var missingOriginals: [Original] = []
    /// Weak guesses are hidden when a stronger suggestion covers the same place.
    public var weak = false

    public var cautions: [String] { checks.filter { $0.state == .caution }.map(\.text) }
}
