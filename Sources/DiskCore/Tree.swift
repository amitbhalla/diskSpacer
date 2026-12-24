import Foundation
import os

public struct FileEntry: Sendable {
    public var name: String
    /// Bytes this file occupies on disk. Zero for the 2nd+ hard link to data that was already counted.
    public var alloc: Int64
    public var logical: Int64
    public var mtime: Int32
    public var created: Int32
    /// Last time anything about the file changed, including being moved here. Nobody can set this by hand.
    public var changed: Int32
    public var kind: Kind
    public var isSymlink: Bool
    public var isCloudOnly: Bool
}

/// A file whose blocks are shared with other files (hard link or APFS clone).
struct SharedFile {
    var index: Int32
    var refs: UInt32
    var key: UInt64
    var alloc: Int64
    var privateBytes: Int64
}

public enum Mark: UInt8, Sendable { case none, review, safe }

/// One folder. All mutable state is protected by the owning `FileTree.lock`.
public final class DirNode {
    public let name: String
    public internal(set) var parent: DirNode?
    public internal(set) var dirs: [DirNode] = []
    public internal(set) var files: [FileEntry] = []
    var shared: [SharedFile]?
    public internal(set) var alloc: Int64 = 0
    public internal(set) var logical: Int64 = 0
    public internal(set) var fileCount = 0
    public internal(set) var dirCount = 0
    public internal(set) var kinds = KindTotals()
    public internal(set) var mtime: Int32 = 0
    public internal(set) var created: Int32 = 0
    /// Newest modification of any file below this folder.
    public internal(set) var latest: Int32 = 0
    /// Bytes below this folder that carry a "safe" suggestion.
    public internal(set) var clearable: Int64 = 0
    public internal(set) var mark: Mark = .none
    public internal(set) var unreadable = false
    var pending: Int32 = 1
    var context: Kind.Context = .none
    public var isComplete: Bool { pending == 0 }

    init(name: String, parent: DirNode?) { self.name = name; self.parent = parent }

    public var dominantKind: Kind {
        var best = 0
        for i in 1..<Kind.allCases.count where kinds[i] > kinds[best] { best = i }
        return Kind(rawValue: UInt8(best)) ?? .other
    }
}

public final class FileTree: @unchecked Sendable {
    public let rootPath: String
    public let root: DirNode
    private let _lock = OSAllocatedUnfairLock()

    public init(rootPath: String) {
        self.rootPath = rootPath
        root = DirNode(name: rootPath, parent: nil)
    }

    deinit {
        // Parents are strong references, so break the cycles by hand, off the main thread and without recursion.
        let r = root
        DispatchQueue.global(qos: .utility).async {
            var stack = [r]
            while let n = stack.popLast() { stack.append(contentsOf: n.dirs); n.dirs = []; n.files = []; n.parent = nil }
        }
    }

    @discardableResult
    public func locked<T>(_ body: () throws -> T) rethrows -> T {
        _lock.lock(); defer { _lock.unlock() }
        return try body()
    }

    public func path(of node: DirNode) -> String {
        var parts: [String] = []
        var n = node
        while let p = n.parent { parts.append(n.name); n = p }
        if parts.isEmpty { return rootPath }
        let base = rootPath == "/" ? "" : rootPath
        return base + "/" + parts.reversed().joined(separator: "/")
    }

    /// Folder at an absolute path, if it is part of this tree. Call inside `locked`.
    public func node(at path: String) -> DirNode? {
        if path == rootPath { return root }
        let base = rootPath == "/" ? "/" : rootPath + "/"
        guard path.hasPrefix(base) else { return nil }
        var n = root
        for part in path.dropFirst(base.count).split(separator: "/") {
            guard let next = n.dirs.first(where: { $0.name == part }) else { return nil }
            n = next
        }
        return n
    }

    // MARK: Marks

    public func setMark(_ mark: Mark, at path: String) {
        locked {
            guard let n = node(at: path), n.mark != mark else { return }
            let was = n.mark == .safe ? n.clearable : 0
            n.mark = mark
            // Bytes already claimed by safe folders nested inside must not be counted twice.
            let nested = n.dirs.reduce(Int64(0)) { $0 + $1.clearable }
            let now = mark == .safe ? n.alloc : nested
            let delta = now - (was != 0 ? was : n.clearable)
            guard !hasSafeAncestor(n) else { n.clearable = now; return }
            var p: DirNode? = n
            while let q = p { q.clearable += delta; p = q.parent }
        }
    }

    private func hasSafeAncestor(_ n: DirNode) -> Bool {
        var p = n.parent
        while let q = p { if q.mark == .safe { return true }; p = q.parent }
        return false
    }

    // MARK: Removal

    /// Drops a file or folder from the tree after it was removed on disk, keeping every total right.
    public func remove(path: String) {
        locked {
            if let n = node(at: path), let parent = n.parent {
                parent.dirs.removeAll { $0 === n }
                let inSafe = hasSafeAncestor(n)
                subtract(from: parent, alloc: n.alloc, logical: n.logical, files: n.fileCount, dirs: n.dirCount + 1, kinds: n.kinds,
                         clearable: inSafe ? n.alloc : n.clearable)
                return
            }
            let ns = path as NSString
            guard let parent = node(at: ns.deletingLastPathComponent),
                  let i = parent.files.firstIndex(where: { $0.name == ns.lastPathComponent }) else { return }
            let f = parent.files.remove(at: i)
            parent.shared = parent.shared?.compactMap { s in
                if s.index == i { return nil }
                var s = s; if s.index > i { s.index -= 1 }; return s
            }
            var k = KindTotals(); k[Int(f.kind.rawValue)] = f.alloc
            var safe = parent.mark == .safe
            if !safe { safe = hasSafeAncestor(parent) }
            subtract(from: parent, alloc: f.alloc, logical: f.logical, files: 1, dirs: 0, kinds: k, clearable: safe ? f.alloc : 0)
        }
    }

    private func subtract(from node: DirNode, alloc: Int64, logical: Int64, files: Int, dirs: Int, kinds: KindTotals, clearable: Int64) {
        var p: DirNode? = node
        while let q = p {
            q.alloc -= alloc; q.logical -= logical; q.fileCount -= files; q.dirCount -= dirs; q.kinds &-= kinds
            q.clearable = max(0, q.clearable - clearable)
            p = q.parent
        }
    }

    // MARK: Honest space accounting

    /// Visits all folders below the given ones, letting go of the lock every few folders so that nothing else has to wait long.
    private func inBatches(_ start: [DirNode], _ visit: (DirNode) -> Bool) {
        var stack = start
        while !stack.isEmpty {
            locked {
                var files = 0
                while files < 2000, let d = stack.popLast() {
                    files += d.files.count + 4
                    if visit(d) { stack.append(contentsOf: d.dirs) }
                }
            }
            sched_yield()
        }
    }

    /// How many bytes would really come back if exactly these paths were deleted together.
    /// APFS clones and hard links only free space once every copy is gone.
    public func reclaimable(paths: [String]) -> Int64 {
        var plain: Int64 = 0
        var groups: [UInt64: (seen: UInt32, refs: UInt32, alloc: Int64, priv: Int64)] = [:]
        func add(_ s: SharedFile) {
            var g = groups[s.key] ?? (0, s.refs, 0, 0)
            g.seen += 1; g.alloc = max(g.alloc, s.alloc); g.priv += s.privateBytes
            groups[s.key] = g
        }
        var folders: [DirNode] = []
        locked {
            for path in Self.withoutNested(paths) {
                if let n = node(at: path) { folders.append(n); continue }
                let ns = path as NSString
                guard let p = node(at: ns.deletingLastPathComponent),
                      let i = p.files.firstIndex(where: { $0.name == ns.lastPathComponent }) else { continue }
                if let s = p.shared?.first(where: { $0.index == i }) { add(s) } else { plain += p.files[i].alloc }
            }
        }
        inBatches(folders) { d in
            for f in d.files { plain += f.alloc }
            for s in d.shared ?? [] { plain -= d.files[Int(s.index)].alloc; add(s) }
            return true
        }
        return groups.values.reduce(plain) { $0 + ($1.seen >= $1.refs ? $1.alloc : min($1.priv, $1.alloc)) }
    }

    /// Removes duplicates and anything already contained in another path of the list.
    public static func withoutNested(_ paths: [String]) -> [String] {
        let set = Set(paths)
        return set.filter { p in
            var cur = (p as NSString).deletingLastPathComponent
            while cur.count > 1 {
                if set.contains(cur) { return false }
                cur = (cur as NSString).deletingLastPathComponent
            }
            return true
        }.sorted()
    }

    // MARK: Queries

    public struct FoundFile: Sendable {
        public let path: String
        public let entry: FileEntry
    }

    /// Largest files below the root that pass the filter.
    public func largestFiles(limit: Int, minimum: Int64 = 1_000_000, where keep: (FileEntry) -> Bool) -> [FoundFile] {
        var hits: [(DirNode, FileEntry)] = []
        inBatches([root]) { d in
            guard d.alloc >= minimum else { return false }
            for f in d.files where f.alloc >= minimum && keep(f) { hits.append((d, f)) }
            return true
        }
        let top = hits.sorted { $0.1.alloc > $1.1.alloc }.prefix(limit)
        return locked { top.map { FoundFile(path: Self.join(path(of: $0.0), $0.1.name), entry: $0.1) } }
    }

    public enum Hit { case dir(DirNode, String), file(FileEntry, String) }

    public func search(_ text: String, limit: Int) -> [Hit] {
        var out: [(Int64, DirNode, FileEntry?)] = []
        func fits(_ n: String) -> Bool { n.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        inBatches([root]) { d in
            if d !== root, fits(d.name) { out.append((d.alloc, d, nil)) }
            for f in d.files where fits(f.name) { out.append((f.alloc, d, f)) }
            return true
        }
        let top = out.sorted { $0.0 > $1.0 }.prefix(limit)
        return locked {
            top.map { _, d, f in
                if let f { return .file(f, Self.join(path(of: d), f.name)) }
                return .dir(d, path(of: d))
            }
        }
    }

    public static func join(_ a: String, _ b: String) -> String { a == "/" ? "/" + b : a + "/" + b }
}
