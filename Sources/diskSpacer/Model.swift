import SwiftUI
import AppKit
import DiskCore

struct Row: Identifiable, Equatable, Sendable {
    var path: String
    var name: String
    var isDir: Bool
    var alloc: Int64
    var share: Double
    var items: Int
    var modified: Int32
    var created: Int32
    var kind: Kind
    var mark: Mark
    var clearable: Int64
    var note: String?
    var id: String { path }
}

enum Screen: String, CaseIterable { case map = "Map", cleanup = "Clean up", largest = "Largest files" }
enum SortKey: String { case name, size, clearable, items, modified, created, kind, location }

struct Volume {
    var total: Int64 = 0, free: Int64 = 0
    static func current() -> Volume {
        let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        return Volume(total: Int64(v?.volumeTotalCapacity ?? 0), free: Int64(v?.volumeAvailableCapacity ?? 0))
    }
}

/// Everything about one pending removal, from review through to the result.
@MainActor @Observable final class Removal: Identifiable {
    struct Item: Identifiable, Sendable {
        enum Status: Equatable, Sendable { case waiting, working, done, skipped(String) }
        var path: String
        var title: String
        var bytes: Int64
        var isDir: Bool
        var suggestion: Suggestion?
        var identity: Remover.Identity?
        var assessment: Assessment?
        var status: Status = .waiting
        var paths: [String] { suggestion?.paths ?? [path] }
        var id: String { path }
        var isProven: Bool { suggestion?.tier == .safe }
        var warnings: [String] { (isProven ? [] : (suggestion?.cautions ?? [])) + (assessment?.warnings ?? []) }
    }
    enum Phase { case checking, ready, running, finished }
    var items: [Item]
    var phase = Phase.checking
    var reclaim: Int64 = 0
    var acknowledged = false
    var removed: [Removed] = []
    var cancelled = false
    var freed: Int64?
    var message: String?
    init(_ items: [Item]) { self.items = items }

    var allowed: [Item] { items.filter { $0.assessment?.blocked == nil } }
    var bytes: Int64 { allowed.reduce(0) { $0 + $1.bytes } }
    var needsAcknowledgement: Bool { allowed.contains { !$0.warnings.isEmpty } }
    var canStart: Bool { phase == .ready && !allowed.isEmpty && (acknowledged || !needsAcknowledgement) }
}

@MainActor @Observable final class AppModel {
    var session: ScanSession?
    var progress = ScanProgress()
    var analysing = false
    var screen = Screen.map
    var showRemoved = false
    var volume = Volume.current()

    var current = ""
    private var back: [String] = []
    private var forward: [String] = []
    var rows: [Row] = []
    var tiles: [Tile] = []
    var tilesFor = ""
    var folder = FolderFacts()
    var selection: Set<String> = []
    var selectionReclaim: Int64 = 0
    var sort = SortKey.size
    var ascending = false
    var search = ""
    var mapSize = CGSize.zero
    var zoomFrom: CGRect?

    var suggestions: [Suggestion] = []
    var safeTotal: Int64 = 0
    var reviewTotal: Int64 = 0
    var picked: Set<String> = []
    var pickedReclaim: Int64 = 0
    var focused: String?
    var idleDays = 0
    var kindFilter: Kind?
    var ageFilter = 0

    var removal: Removal?
    var history: [Removed] = []
    var preview: URL?
    var notice: Notice?
    var busyRepo: String?
    var writingRequirements: String?
    /// Folders whose packages are being compared with their originals, and how far the downloads are.
    var comparing: Set<String> = []
    var compared = 0
    var toCompare = 0

    struct FolderFacts: Sendable { var alloc: Int64 = 0, files = 0, folders = 0, clearable: Int64 = 0, kinds = KindTotals(), latest: Int32 = 0 }
    struct Notice: Identifiable { let id = UUID(); let title: String; let text: String }

    let remover = Remover()
    private var refreshing = false
    private var dirty = false
    private var ticker: Task<Void, Never>?
    private var seenVersion = -1
    private var clearCache: (path: String, version: Int, here: Int64, rows: [String: Int64]) = ("", -1, 0, [:])

    init() { history = remover.history }

    var isScanning: Bool { session != nil && !progress.finished }
    var root: String { session?.tree.rootPath ?? "" }
    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }
    var canGoUp: Bool { session != nil && current != root }
    @ObservationIgnored var remembersFolders = true
    var recents: [String] { (UserDefaults.standard.stringArray(forKey: "recents") ?? []).filter { FS.isRealDir($0) } }

    // MARK: Scanning

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.showsHiddenFiles = true
        p.prompt = "Scan"; p.message = "Choose a folder to map"
        if p.runModal() == .OK, let u = p.url { scan(u.path) }
    }

    func scan(_ path: String) {
        guard FS.isRealDir(Scanner.canonical(path)) else { notice = Notice(title: "That folder is not there", text: FS.tilde(path)); return }
        session?.cancel()
        ticker?.cancel()
        let s = ScanSession(path: path)
        session = s
        current = s.tree.rootPath
        back = []; forward = []; rows = []; tiles = []; selection = []; picked = []; suggestions = []; focused = nil
        safeTotal = 0; reviewTotal = 0; folder = FolderFacts(); search = ""; progress = ScanProgress(); seenVersion = -1
        analysing = true; showRemoved = false
        var r = recents.filter { $0 != current }; r.insert(current, at: 0)
        if remembersFolders { UserDefaults.standard.set(Array(r.prefix(6)), forKey: "recents") }
        s.start()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.session === s else { return }
                let done = s.scanner.progress.finished && s.analysisDone
                self.progress = s.scanner.progress
                self.analysing = !s.analysisDone
                await self.refresh()
                if done { self.volume = .current(); return }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    func stop() { session?.cancel() }
    func rescan() { if session != nil { let keep = current; let r = root; scan(r); if FS.isInside(keep, r) { pending = keep } } }
    private var pending: String?

    // MARK: Navigation

    func open(_ path: String, from rect: CGRect? = nil) {
        guard let s = session, FS.isInside(path, root), path != current, s.tree.locked({ s.tree.node(at: path) }) != nil else { return }
        back.append(current); forward = []
        go(path, rect)
    }
    private func go(_ path: String, _ rect: CGRect? = nil) { zoomFrom = rect; current = path; selection = []; search = ""; showRemoved = false; if screen != .map { screen = .map }; touch() }
    func goBack() { guard let p = back.popLast() else { return }; forward.append(current); go(p) }
    func goForward() { guard let p = forward.popLast() else { return }; back.append(current); go(p) }
    func goUp() { if canGoUp { open(FS.parent(current)) } }
    /// Shows one item where it lives.
    func reveal(_ path: String) {
        let parent = FS.parent(path)
        if parent == current { showRemoved = false; screen = .map; search = ""; touch() } else { open(parent) }
        selection = [path]; updateSelection()
    }

    // MARK: Snapshots. Heavy work runs off the main thread, so the window never waits for the disk.

    func touch() { Task { await refresh() } }

    private func refresh() async {
        if refreshing { dirty = true; return }
        guard let s = session else { return }
        refreshing = true
        defer { refreshing = false; if dirty { dirty = false; touch() } }
        if let p = pending, s.tree.locked({ s.tree.node(at: p) }) != nil { pending = nil; current = p }
        let tree = s.tree
        // The folder may have vanished through a removal.
        while tree.locked({ tree.node(at: current) }) == nil, current != tree.rootPath, FS.isInside(current, tree.rootPath) { current = FS.parent(current) }
        let path = current, size = mapSize, key = sort, asc = ascending, scr = screen, text = search.trimmingCharacters(in: .whitespaces)
        let kf = kindFilter, age = ageFilter, version = s.suggestionVersion, newSuggestions = version != seenVersion
        let cached = clearCache
        struct Out: Sendable { var clear: (path: String, version: Int, here: Int64, rows: [String: Int64])?; var facts = FolderFacts(); var rows: [Row] = []; var tiles: [Tile] = []; var sug: [Suggestion]?; var safe: Int64 = 0; var review: Int64 = 0 }
        let out = await Task.detached(priority: .userInitiated) { () -> Out in
            var o = Out()
            guard let node = tree.locked({ tree.node(at: path) }) else { return o }
            o.facts = tree.locked { FolderFacts(alloc: node.alloc, files: node.fileCount, folders: node.dirCount, clearable: node.clearable, kinds: node.kinds, latest: node.latest) }
            if !text.isEmpty { o.rows = Self.searchRows(tree, text) }
            else if scr == .largest { o.rows = Self.largeRows(tree, kf, age) }
            else { o.rows = Self.folderRows(tree, node, path) }
            if scr != .largest, text.isEmpty {
                var c = cached
                if c.path != path || c.version != version { c = Self.clearable(s, path, version); o.clear = c }
                o.facts.clearable = c.here
                for i in o.rows.indices where o.rows[i].clearable > 0 { o.rows[i].clearable = c.rows[o.rows[i].path] ?? (o.rows[i].mark == .safe ? o.rows[i].clearable : 0) }
            }
            Self.order(&o.rows, key, asc)
            if size.width > 10, scr == .map { o.tiles = Treemap.layout(tree: tree, node: node, path: path, in: CGRect(origin: .zero, size: size)) }
            if newSuggestions {
                let all = s.suggestions()
                o.sug = all
                o.safe = tree.reclaimable(paths: all.filter { $0.tier == .safe && $0.action == .trash }.flatMap(\.paths))
                o.review = tree.reclaimable(paths: all.filter { $0.tier == .review && $0.action == .trash }.flatMap(\.paths))
            }
            return o
        }.value
        guard session === s, path == current else { dirty = true; return }
        folder = out.facts
        if let c = out.clear { clearCache = c }
        if rows != out.rows { rows = out.rows }
        tiles = out.tiles; tilesFor = path
        if let g = out.sug {
            suggestions = g; safeTotal = out.safe; reviewTotal = out.review; seenVersion = version
            let ids = Set(g.map(\.id))
            if !picked.isSubset(of: ids) { picked.formIntersection(ids) }
            updatePicked()
        }
    }

    /// What a folder and each thing in it would really give back, counting only safe suggestions.
    nonisolated static func clearable(_ s: ScanSession, _ path: String, _ version: Int) -> (path: String, version: Int, here: Int64, rows: [String: Int64]) {
        let safe = s.suggestions().filter { $0.tier == .safe && $0.action == .trash }.flatMap(\.paths)
        if safe.contains(where: { FS.isInside(path, $0) }) { return (path, version, s.tree.reclaimable(paths: [path]), [:]) }
        let inside = safe.filter { FS.isInside($0, path) }
        var groups: [String: [String]] = [:]
        for p in inside { groups[FileTree.join(path, String(p.dropFirst(path == "/" ? 1 : path.count + 1).prefix { $0 != "/" })), default: []].append(p) }
        return (path, version, s.tree.reclaimable(paths: inside), groups.mapValues { s.tree.reclaimable(paths: $0) })
    }

    nonisolated static func folderRows(_ tree: FileTree, _ node: DirNode, _ path: String) -> [Row] {
        tree.locked {
            let total = Double(max(node.alloc, 1))
            var inSafe = false
            var p: DirNode? = node
            while let q = p { if q.mark == .safe { inSafe = true }; p = q.parent }
            var out: [Row] = []
            out.reserveCapacity(node.dirs.count + node.files.count)
            for d in node.dirs { out.append(row(d, FileTree.join(path, d.name), total, inSafe)) }
            for f in node.files { out.append(row(f, FileTree.join(path, f.name), total, inSafe)) }
            return out
        }
    }
    nonisolated static func row(_ d: DirNode, _ path: String, _ total: Double, _ inSafe: Bool) -> Row {
        Row(path: path, name: d.name, isDir: true, alloc: d.alloc, share: Double(d.alloc) / total, items: d.fileCount, modified: max(d.latest, d.fileCount == 0 ? d.mtime : 0), created: d.created,
            kind: d.dominantKind, mark: inSafe ? .safe : d.mark, clearable: inSafe ? d.alloc : d.clearable, note: d.unreadable ? "No access" : nil)
    }
    nonisolated static func row(_ f: FileEntry, _ path: String, _ total: Double, _ inSafe: Bool) -> Row {
        Row(path: path, name: f.name, isDir: false, alloc: f.alloc, share: Double(f.alloc) / total, items: 1, modified: f.mtime, created: f.created, kind: f.kind,
            mark: inSafe ? .safe : .none, clearable: inSafe ? f.alloc : 0, note: f.isSymlink ? "Link" : f.isCloudOnly ? "In iCloud only" : nil)
    }
    nonisolated static func largeRows(_ tree: FileTree, _ kind: Kind?, _ days: Int) -> [Row] {
        let limit = days > 0 ? Int32(clamping: Int(Date().timeIntervalSince1970) - days * 86400) : Int32.max
        let hits = tree.largestFiles(limit: 500) { (kind == nil || $0.kind == kind) && $0.mtime <= limit }
        let top = Double(max(hits.first?.entry.alloc ?? 1, 1))
        return hits.map { row($0.entry, $0.path, top, false) }
    }
    nonisolated static func searchRows(_ tree: FileTree, _ text: String) -> [Row] {
        let hits = tree.search(text, limit: 1000)
        return tree.locked {
            let rows = hits.map { h -> Row in switch h { case .dir(let d, let p): row(d, p, 1, false); case .file(let f, let p): row(f, p, 1, false) } }
            let top = Double(max(rows.map(\.alloc).max() ?? 1, 1))
            return rows.map { var r = $0; r.share = Double(r.alloc) / top; return r }
        }
    }
    nonisolated static func order(_ rows: inout [Row], _ key: SortKey, _ asc: Bool) {
        func by<T: Comparable>(_ f: (Row) -> T) { rows.sort { let a = f($0), b = f($1); return a == b ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : asc ? a < b : a > b } }
        switch key {
        case .name: rows.sort { let r = $0.name.localizedStandardCompare($1.name); return r == .orderedSame ? $0.path < $1.path : (r == .orderedAscending) == asc }
        case .size: by(\.alloc)
        case .clearable: by(\.clearable)
        case .items: by(\.items)
        case .modified: by(\.modified)
        case .created: by(\.created)
        case .kind: by { $0.kind.title }
        case .location: by { FS.parent($0.path) }
        }
    }

    // MARK: Selection

    func updateSelection() {
        guard let tree = session?.tree else { return }
        let sel = Array(selection)
        guard !sel.isEmpty else { selectionReclaim = 0; return }
        Task { let v = await Task.detached { tree.reclaimable(paths: sel) }.value; if Set(sel) == selection { selectionReclaim = v } }
    }

    func updatePicked() {
        guard let tree = session?.tree else { return }
        let ids = picked, paths = suggestions.filter { ids.contains($0.id) }.flatMap(\.paths)
        guard !paths.isEmpty else { pickedReclaim = 0; return }
        Task { let v = await Task.detached { tree.reclaimable(paths: paths) }.value; if ids == picked { pickedReclaim = v } }
    }

    func visible(_ tier: Tier) -> [Suggestion] {
        let limit = idleDays > 0 ? Int32(clamping: Int(Date().timeIntervalSince1970) - idleDays * 86400) : Int32.max
        return suggestions.filter { $0.tier == tier && $0.lastUsed <= limit }
    }

    // MARK: Removing

    func askToRemove(paths: Set<String>) {
        guard let tree = session?.tree, removal == nil else { return }
        let bySuggestion = Dictionary(suggestions.filter { $0.action == .trash && $0.paths.count == 1 }.map { ($0.paths[0], $0) }, uniquingKeysWith: { a, _ in a })
        let items = FileTree.withoutNested(Array(paths)).filter { $0 != root }.map { p -> Removal.Item in
            let size: Int64 = tree.locked {
                if let n = tree.node(at: p) { return n.alloc }
                return tree.node(at: FS.parent(p))?.files.first { $0.name == FS.name(p) }?.alloc ?? 0
            }
            return Removal.Item(path: p, title: FS.name(p), bytes: size, isDir: FS.isRealDir(p), suggestion: bySuggestion[p])
        }
        if items.isEmpty { notice = Notice(title: "Choose something inside this folder", text: "The folder you scanned cannot be removed from here."); return }
        begin(items, tree)
    }

    func askToRemovePicked() {
        guard let tree = session?.tree, removal == nil else { return }
        let items = suggestions.filter { picked.contains($0.id) && $0.action == .trash }
            .map { Removal.Item(path: $0.id, title: $0.title, bytes: $0.alloc, isDir: true, suggestion: $0) }
        guard !items.isEmpty else { return }
        begin(items, tree)
    }

    private func begin(_ items: [Removal.Item], _ tree: FileTree) {
        let r = Removal(items.sorted { $0.bytes > $1.bytes })
        removal = r
        let list = r.items
        Task {
            let checked = await Task.detached { () -> ([Removal.Item], Int64) in
                let use = InUse.snapshot(), refs = References(home: FS.home)
                var out = list
                for i in out.indices {
                    out[i].identity = Remover.identity(out[i].paths[0])
                    if out[i].isProven {
                        var a = Assessment()
                        a.blocked = out[i].paths.lazy.compactMap { Guardrail.blockReason($0) }.first
                        out[i].assessment = a
                    } else {
                        // Looked at afresh: the scan may still be running, or be hours old.
                        var all = Assessment(), size: Int64 = 0
                        for p in out[i].paths {
                            let now = out[i].isDir ? FileTree.read(p) : tree
                            var a = Assessor.assess(p, tree: now, inUse: use, refs: refs)
                            if out[i].isDir, let now { size += now.locked { now.root.alloc } }
                            if out[i].paths.count > 1 { let n = FS.name(p); a.warnings = a.warnings.map { "\(n): \($0)" }; a.notes = a.notes.map { "\(n): \($0)" } }
                            all.blocked = all.blocked ?? a.blocked; all.warnings += a.warnings; all.notes += a.notes
                        }
                        out[i].assessment = all
                        if out[i].isDir { out[i].bytes = size }
                    }
                }
                let ok = out.filter { $0.assessment?.blocked == nil }.flatMap(\.paths)
                return (out, tree.reclaimable(paths: ok))
            }.value
            guard removal === r else { return }
            r.items = checked.0; r.reclaim = checked.1; r.phase = .ready
        }
    }

    func runRemoval(_ r: Removal) {
        guard r.canStart, let s = session else { return }
        r.phase = .running
        let remover = remover
        Task {
            var rules: Rules?, rulesAge = Date.distantPast
            for i in r.items.indices {
                if r.cancelled { r.items[i].status = .skipped("Stopped before this one."); continue }
                if let b = r.items[i].assessment?.blocked { r.items[i].status = .skipped(b); continue }
                r.items[i].status = .working
                let item = r.items[i]
                if item.isProven, Date().timeIntervalSince(rulesAge) > 3 { rules = await Task.detached { Rules() }.value; rulesAge = Date() }
                let live = rules, tree = s.tree
                let result = await Task.detached { () -> (done: [(String, Removed)], error: String?) in
                    if item.isProven, let sug = item.suggestion {
                        guard let live else { return ([], "Could not check it again.") }
                        // The promise "safe" is only as good as its last check, so check again now.
                        if let why = live.objection(to: sug) { return ([], why) }
                    }
                    var done: [(String, Removed)] = []
                    for p in item.paths {
                        let (bytes, rec) = (tree.locked { tree.node(at: p)?.alloc } ?? item.bytes, tree.reclaimable(paths: [p]))
                        do { done.append((p, try remover.trash(p, expected: item.paths.count == 1 ? item.identity : nil, bytes: bytes, reclaim: rec, label: item.paths.count > 1 ? FS.name(FS.parent(p)) + "/" + FS.name(p) : item.title, restore: item.suggestion?.command))) }
                        catch { return (done, done.isEmpty ? error.localizedDescription : "\(done.count) of \(item.paths.count) parts were moved, the rest stayed. \(error.localizedDescription)") }
                    }
                    return (done, nil)
                }.value
                for (p, x) in result.done { r.removed.append(x); s.didRemove(p) }
                r.items[i].status = result.error.map { .skipped($0) } ?? .done
            }
            selection = []; selectionReclaim = 0; picked = []; pickedReclaim = 0
            history = remover.history
            r.phase = .finished
            touch()
        }
    }

    func free(_ items: [Removed], for r: Removal? = nil) {
        let remover = remover
        Task {
            let before = Volume.current().free
            let errors = await Task.detached { items.compactMap { x -> String? in do { try remover.free(x); return nil } catch { return "\(x.label): \(error.localizedDescription)" } } }.value
            history = remover.history; volume = .current()
            if errors.count < items.count { r?.freed = max(0, volume.free - before) }
            if let e = errors.first { notice = Notice(title: errors.count == 1 ? "One item could not be erased" : "\(errors.count) items could not be erased", text: e) }
        }
    }

    func putBack(_ items: [Removed], for r: Removal? = nil) {
        let remover = remover
        Task {
            let errors = await Task.detached { items.reversed().compactMap { x -> String? in do { try remover.putBack(x); return nil } catch { return "\(x.label): \(error.localizedDescription)" } } }.value
            history = remover.history
            if let r { r.message = errors.isEmpty ? "Everything is back where it was." : nil; r.removed = r.removed.filter { x in history.first { $0.id == x.id }?.state == .inTrash } }
            if let e = errors.first { notice = Notice(title: errors.count == 1 ? "One item could not be put back" : "\(errors.count) items could not be put back", text: e) }
            if session != nil, !isScanning { rescan() }
        }
    }

    func refreshHistory() { let r = remover; Task { await Task.detached { r.refresh() }.value; history = r.history; volume = .current() } }

    // MARK: Git and Python helpers

    func runGit(_ s: Suggestion) {
        guard busyRepo == nil, let ses = session else { return }
        busyRepo = s.id
        let repo = FS.parent(s.paths[0]), remover = remover
        Task {
            let out = await Task.detached { () -> Result<String, Error> in
                Result {
                    if s.action == .gitCompact { let n = try GitOps(repo: repo).compact(); return n > 1_000_000 ? "Saved \(Fmt.bytes(n)). Every version is still there." : "Already about as small as it gets. Every version is still there." }
                    let r = try remover.trimGit(repo, bytes: s.reclaim)
                    return "The old history (\(Fmt.bytes(r.bytes))) is in the Trash. Free it, or put it back, under Removed."
                }
            }.value
            busyRepo = nil
            history = remover.history; volume = .current()
            switch out {
            case .success(let t): ses.drop(s.id); notice = Notice(title: s.action == .gitCompact ? "History packed" : "History trimmed", text: t); touch()
            case .failure(let e): notice = Notice(title: "Nothing was changed", text: e.localizedDescription)
            }
        }
    }

    func writeRequirements(_ s: Suggestion) {
        guard writingRequirements == nil, let ses = session else { return }
        writingRequirements = s.id
        Task {
            let out = await Task.detached { () -> Result<(PythonEnv.WriteResult, Suggestion?), Error> in
                Result {
                    guard let e = PythonEnv(path: s.id) else { throw Remover.Failure(text: "This is no longer a Python environment.") }
                    let r = try e.writeRequirements(project: FS.parent(s.id))
                    return (r, ses.reevaluate(s.id))
                }
            }.value
            writingRequirements = nil
            switch out {
            case .success(let (r, now)):
                let next = now?.tier == .safe ? " It has moved to “Safe to remove”." : ""
                notice = Notice(title: "\(FS.name(r.file)) created", text: "\(plural(r.packages, "package")) recorded in \(FS.tilde(FS.parent(r.file))). \(r.message)\(next)")
                touch()
            case .failure(let e): notice = Notice(title: "No file was created", text: e.localizedDescription)
            }
        }
    }

    /// Downloads the originals that npm no longer keeps and judges the folders again.
    func compareOriginals(_ list: [Suggestion]) {
        guard comparing.isEmpty, let ses = session else { return }
        let ids = list.map(\.id), wanted = Array(Set(list.flatMap(\.missingOriginals)))
        guard !wanted.isEmpty else { return }
        comparing = Set(ids); compared = 0; toCompare = wanted.count
        Task {
            let failed = await Originals.shared.fetch(wanted) { n in Task { @MainActor [weak self] in self?.compared = n } }
            let now = await Task.detached { ses.reevaluate(ids) }.value
            comparing = []
            let safe = now.filter { $0.tier == .safe }.count
            var text = safe == 0 ? "" : "\(plural(safe, "item")) proven and moved to “Safe to remove”."
            if failed > 0 { text += " \(plural(failed, "package")) could not be downloaded. Check your internet connection; a package may also have been withdrawn." }
            else if safe < ids.count { text += " \(plural(ids.count - safe, "item")) stayed under “Your call”. Click one to see why." }
            notice = Notice(title: "Comparison finished", text: text.trimmingCharacters(in: .whitespaces))
            touch()
        }
    }

    func copy(_ t: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string) }
    func finder(_ paths: [String]) { NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) }) }
}
