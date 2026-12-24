import Foundation

/// One scan plus the live stream of suggestions that comes out of it.
public final class ScanSession: @unchecked Sendable {
    public let scanner: Scanner
    public var tree: FileTree { scanner.tree }
    private let lock = NSLock()
    private var found: [String: Suggestion] = [:]
    private var version = 0
    private var rulesReady: Rules?
    private let queue = OperationQueue()
    private let setup = DispatchGroup()
    private let home: String
    public private(set) var analysisDone = false
    public var onDone: (() -> Void)?

    public init(path: String, home: String = FS.home) {
        self.home = home
        scanner = Scanner(path: path)
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .utility
    }

    public func start() {
        setup.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let r = Rules(home: home)
            lock.withLock { rulesReady = r }
            setup.leave()
        }
        let probe = Rules(home: home, inUse: InUse(uses: [], reliable: false), refs: References.none(home))
        scanner.onFolderComplete = { [weak self] node, path in
            guard let self, probe.isCandidate(path) else { return }
            queue.addOperation { [weak self] in
                guard let self else { return }
                setup.wait()
                guard !scanner.progress.cancelled, let rules = lock.withLock({ self.rulesReady }) else { return }
                if let s = rules.evaluate(tree: tree, node: node, path: path) { add(s, rules) }
            }
        }
        scanner.onFinish = { [weak self] p in
            guard let self else { return }
            queue.addBarrierBlock { [weak self] in
                guard let self else { return }
                setup.wait()
                if !p.cancelled, let rules = lock.withLock({ self.rulesReady }) { for s in rules.leftovers(tree: tree) { add(s, rules) } }
                lock.withLock { self.analysisDone = true; self.version += 1 }
                onDone?()
            }
        }
        scanner.start()
    }

    public func cancel() { scanner.cancel(); queue.cancelAllOperations() }

    private func add(_ s: Suggestion, _ rules: Rules) {
        var s = s
        if (s.rule == "pycache" || s.rule == "pytool"), s.tier == .safe {
            // Hundreds of tiny folders become one line per project.
            let path = s.paths[0]
            let owner = Git.repo(above: FS.parent(path)) ?? topProject(path)
            let key = "pycache:" + owner
            lock.withLock {
                if var g = found[key] {
                    g.paths.append(path); g.alloc += s.alloc; g.reclaim += s.reclaim; g.lastUsed = max(g.lastUsed, s.lastUsed)
                    g.title = "Python caches (\(g.paths.count) folders)"
                    found[key] = g
                } else {
                    s.id = key; s.title = "Python caches"; s.location = FS.tilde(owner)
                    s.what = "Compiled copies and test caches that Python makes for “\(FS.name(owner))”."
                    s.restore = "Python recreates them the next time the code runs."
                    s.checks = [.pass("Every compiled file still has its .py source"), .pass("Not part of the project’s git history"), .pass("No running program is using them")]
                    found[key] = s
                }
                version += 1
            }
        } else { lock.withLock { found[s.id] = s; version += 1 } }
        if s.action == .trash { for p in s.paths { tree.setMark(s.tier == .safe ? .safe : .review, at: p) } }
    }

    private func topProject(_ path: String) -> String {
        let base = FS.isInside(path, tree.rootPath) ? tree.rootPath : home
        let rel = path.dropFirst(base.count).split(separator: "/")
        return rel.count > 1 ? base + "/" + rel[0] : base
    }

    public var suggestionVersion: Int { lock.withLock { version } }

    /// Current suggestions, biggest gain first, without weak guesses that a stronger one already covers.
    public func suggestions(minimum: Int64 = 1_000_000) -> [Suggestion] {
        let all = lock.withLock { Array(found.values) }
        let strong = Set(all.filter { !$0.weak }.flatMap(\.paths))
        return all.filter { s in
            guard s.alloc >= minimum else { return false }
            guard s.weak else { return true }
            var p = s.paths[0]
            while p.count > 1 { if strong.contains(p) { return false }; p = FS.parent(p) }
            return !strong.contains { FS.isInside($0, s.paths[0]) && $0 != s.paths[0] }
        }.sorted { ($0.reclaim, $0.alloc, $1.id) > ($1.reclaim, $1.alloc, $0.id) }
    }

    /// Judges one place again, e.g. after a requirements file was written.
    public func reevaluate(_ path: String) -> Suggestion? { reevaluate([path]).first }

    @discardableResult
    public func reevaluate(_ paths: [String]) -> [Suggestion] {
        let rules = Rules(home: home)
        lock.withLock { rulesReady = rules }
        return paths.compactMap { again($0, rules) }
    }

    private func again(_ path: String, _ rules: Rules) -> Suggestion? {
        guard let node = tree.locked({ tree.node(at: path) }) else { return nil }
        guard let s = rules.evaluate(tree: tree, node: node, path: path) else { lock.withLock { found[path] = nil; version += 1 }; return nil }
        add(s, rules)
        return s
    }

    public func didRemove(_ path: String) {
        tree.remove(path: path)
        lock.withLock {
            for (k, var s) in found {
                let left = s.paths.filter { !FS.isInside($0, path) }
                if left.count == s.paths.count { continue }
                if left.isEmpty { found[k] = nil } else {
                    s.paths = left
                    s.alloc = tree.locked { left.reduce(0) { $0 + (tree.node(at: $1)?.alloc ?? 0) } }
                    s.reclaim = min(s.reclaim, s.alloc)
                    found[k] = s
                }
            }
            version += 1
        }
    }

    public func drop(_ id: String) { lock.withLock { found[id] = nil; version += 1 } }
}

extension References {
    static func none(_ home: String) -> References { References(empty: home) }
    private init(empty home: String) { self.home = home }
}
