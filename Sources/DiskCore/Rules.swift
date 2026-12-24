import Foundation

/// Decides what can be cleared. Principle: "safe" is never a guess from a folder name.
/// It is earned by passing every check, and any doubt moves the item to "review".
public final class Rules: @unchecked Sendable {
    public let home: String
    let inUse: InUse
    let refs: References

    public init(home: String = FS.home, inUse: InUse, refs: References) { self.home = home; self.inUse = inUse; self.refs = refs }
    public convenience init(home: String = FS.home) { self.init(home: home, inUse: .snapshot(), refs: References(home: home)) }

    struct Folder { let tree: FileTree; let node: DirNode; let path: String
        var name: String { FS.name(path) }
        var project: String { FS.parent(path) }
        /// Visits every folder below (and including) this one. Return false to skip its children.
        func walk(_ visit: (DirNode, String) -> Bool) {
            tree.locked {
                var stack: [(DirNode, String)] = [(node, path)]
                while let (d, p) = stack.popLast() { if visit(d, p) { for c in d.dirs { stack.append((c, p + "/" + c.name)) } } }
            }
        }
        var alloc: Int64 { tree.locked { node.alloc } }
        var fullyRead: Bool { var ok = true; walk { d, _ in if d.unreadable { ok = false }; return ok }; return ok }
        var latest: Int32 { tree.locked { node.latest } }
        func topNames() -> [String] { tree.locked { node.dirs.map(\.name) + node.files.map(\.name) } }
    }

    static let folderNames: Set<String> = ["node_modules", "target", ".venv", "venv", "env", ".next", ".nuxt", ".svelte-kit", ".turbo", ".parcel-cache",
        ".angular", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".build", "dist", "build", "out", "renders", "output",
        "Render Files", "partial_movie_files", "Adobe Premiere Pro Video Previews", "CacheClip", ".git"]

    /// Cheap test on name and place only; `evaluate` does the real work.
    public func isCandidate(_ path: String, isDir: Bool = true) -> Bool {
        if homeRule(path) != nil { return true }
        let n = FS.name(path)
        return (Self.folderNames.contains(n) || n.hasPrefix("blendcache_")) && inProjectSpace(path)
    }

    /// Project rules only apply to places where people keep projects. A `node_modules` inside an app,
    /// an editor extension, Homebrew or a hidden tool folder is part of that tool and is never suggested.
    func inProjectSpace(_ path: String) -> Bool {
        var rel: Substring
        if FS.isInside(path, home) {
            rel = path.dropFirst(home.count + 1)
            if rel.hasPrefix("Library/") || rel.hasPrefix("Applications/") { return false }
        } else if path.hasPrefix("/Volumes/") || path.hasPrefix("/Users/Shared/") || path.hasPrefix("/private/tmp/") || path.hasPrefix("/private/var/folders/") {
            rel = path.dropFirst(1)
        } else { return false }
        let parts = rel.split(separator: "/").dropLast()
        for (i, p) in parts.enumerated() {
            if p == ".claude", i + 1 < parts.count, parts[parts.startIndex + i + 1] == "worktrees" { continue }
            if p.hasPrefix(".") || p.hasSuffix(".app") || p.hasSuffix(".photoslibrary") { return false }
            if p == "node_modules" || p == "site-packages" { return false }
        }
        return true
    }

    public func evaluate(tree: FileTree, node: DirNode, path: String) -> Suggestion? {
        let f = Folder(tree: tree, node: node, path: path)
        guard f.alloc > 0, FS.isRealDir(path) else { return nil }
        var s: Suggestion?
        if let h = homeRule(path) { s = home(f, h) }
        else if inProjectSpace(path) {
            switch f.name {
            case "node_modules": s = nodeModules(f)
            case "target": s = cargoTarget(f)
            case ".venv", "venv", "env": s = venv(f)
            case ".next", ".nuxt", ".svelte-kit", ".turbo", ".parcel-cache", ".angular": s = webBuild(f)
            case "__pycache__": s = pycache(f)
            case ".pytest_cache", ".mypy_cache", ".ruff_cache": s = toolCache(f)
            case ".build": s = swiftBuild(f)
            case "Render Files": s = finalCut(f)
            case "Adobe Premiere Pro Video Previews": s = videoCache(f, "Premiere Pro preview files", allowed: ["mpeg", "mpg", "mov", "mp4", "mxf", "m4v", "wav", "xmp", "cfa", "pek"], "Premiere Pro renders previews again when you open the project (press Return in the timeline).")
            case "CacheClip": s = videoCache(f, "DaVinci Resolve render cache", allowed: ["dvcc", "mov", "mxf", "cache"], "DaVinci Resolve renders its cache again during playback.")
            case "partial_movie_files": s = manim(f)
            case ".git": s = git(f)
            case "dist", "build", "out", "renders", "output": s = outputs(f)
            default: if f.name.hasPrefix("blendcache_") { s = blender(f) }
            }
        }
        guard var r = s else { return nil }
        r.alloc = r.paths == [path] ? f.alloc : tree.locked { r.paths.reduce(0) { $0 + (tree.node(at: $1)?.alloc ?? 0) } }
        if r.action == .trash { r.reclaim = tree.reclaimable(paths: r.paths) }
        if r.lastUsed == 0 { r.lastUsed = f.latest }
        if r.action == .trash {
            if !f.fullyRead { r.checks.append(.caution("Some folders inside could not be read, so not everything was checked.")) }
            guardChecks(&r, f)
        }
        r.tier = r.tier == .safe && r.cautions.isEmpty ? .safe : .review
        return r
    }

    /// Checks shared by every deletable suggestion.
    private func guardChecks(_ r: inout Suggestion, _ f: Folder) {
        let project = r.rule.hasPrefix("home.") ? nil : f.project
        if let who = inUse.user(of: f.path, project: project) { r.checks.append(.caution("In use right now by \(who). Quit it first.")) }
        else if inUse.reliable { r.checks.append(.pass("No running program is using it")) }
        else { r.checks.append(.caution("Could not check whether a program is using it.")) }
        if let who = refs.dependant(on: f.path, project: project) { r.checks.append(.caution("Something on this Mac runs from here: \(who).")) }
        if project != nil {
            switch Git.tracking(f.path) {
            case .tracked(let n): r.checks.append(.caution("\(n) of its files are saved in git, so it is not just generated content."))
            case .untracked: r.checks.append(.pass("Not part of the project’s git history"))
            case .noRepo: break
            case .unknown: r.checks.append(.caution("Git could not say whether these files are tracked."))
            }
        }
    }

    private func make(_ f: Folder, rule: String, _ c: Category, title: String? = nil, tier: Tier, what: String, restore: String, command: String? = nil, checks: [Check]) -> Suggestion {
        Suggestion(id: f.path, paths: [f.path], rule: rule, category: c, title: title ?? f.name, location: FS.tilde(f.project), tier: tier,
                   what: what, restore: restore, command: command, checks: checks, alloc: 0, reclaim: 0, lastUsed: 0)
    }

    /// Repos hidden inside a generated folder mean someone worked in there.
    private func nestedRepo(_ f: Folder, except: Set<String> = []) -> String? {
        var hit: String?
        f.walk { d, p in
            if hit != nil || except.contains(d.name) { return false }
            if d !== f.node, d.name == ".git" { hit = p; return false }
            if d.files.contains(where: { $0.name == ".git" }) { hit = p; return false }
            return true
        }
        return hit
    }

    // MARK: Node

    private func nodeModules(_ f: Folder) -> Suggestion? {
        let project = f.project
        guard let pkg = FS.text(project + "/package.json"), pkg.contains("{") else {
            return make(f, rule: "node", .packages, tier: .review, what: "JavaScript packages, but there is no package.json next to them.",
                        restore: "Reinstall the packages by name with npm.", checks: [.caution("No package.json, so npm install cannot rebuild this folder.")])
        }
        var checks: [Check] = [.pass("package.json lists what to install")]
        // The lockfile may sit at the workspace root.
        var lock: (path: String, tool: String)?
        var dir = project, depth = 0
        while depth < 6, dir.count > 1, lock == nil {
            for (n, t) in [("package-lock.json", "npm"), ("npm-shrinkwrap.json", "npm"), ("pnpm-lock.yaml", "pnpm"), ("yarn.lock", "yarn"), ("bun.lock", "bun"), ("bun.lockb", "bun")] where FS.isFile(dir + "/" + n) {
                if dir == project || FS.exists(dir + "/pnpm-workspace.yaml") || (FS.text(dir + "/package.json")?.contains("\"workspaces\"") ?? false) { lock = (dir + "/" + n, t); break }
            }
            if FS.exists(dir + "/.git") || dir == home { break }
            dir = FS.parent(dir); depth += 1
        }
        let tool = lock?.tool ?? "npm"
        if let lock {
            checks.append(.pass("\(FS.name(lock.path)) pins the exact versions"))
            checks += lockChecks(lock.path, tool: lock.tool, f)
        } else { checks.append(.caution("No lockfile, so a reinstall may bring newer versions.")) }
        let record = (lock.map { FS.parent($0.path) } ?? project) + "/node_modules/"
        if tool == "pnpm" {
            if FS.isFile(record + ".modules.yaml"), let e = Contents.nodeEdited(f, record: record + ".modules.yaml") { checks.append(.caution("“\(e)” was changed or added after the install. It may be yours.")) }
            checks.append(.caution("diskSpacer cannot compare pnpm packages with their originals yet."))
        }
        if let x = Contents.nodeToolFile(f) { checks.append(.caution("“\(x)” is not something a build tool writes there. It may be yours.")) }
        if tool == "pnpm", let x = pnpmStranger(f) { checks.append(.caution("“\(x)” was not put there by pnpm. It may be yours.")) }
        if let r = nestedRepo(f) { checks.append(.caution("Contains a git repository: \(r.dropFirst(f.path.count + 1))")) }
        // The proof: every file is the same as in the published package. Dates can mislead, contents cannot.
        var missing: [Original] = []
        if tool == "npm", let lock, checks.allSatisfy({ $0.state == .pass }), let have = Contents.npmRecord(record + ".package-lock.json") {
            let root = FS.parent(lock.path)
            let p = Contents.npmProof(f, have: have, key: f.path == root + "/node_modules" ? "node_modules" : String(f.path.dropFirst(root.count + 1)), home: home)
            missing = p.missing
            checks.append(Self.verdict(p))
        }
        let cmd = tool == "npm" ? (lock == nil ? "npm install" : "npm ci") : "\(tool) install"
        var s = make(f, rule: "node", .packages, tier: .safe, what: "Packages downloaded for “\(FS.name(project))”.",
                     restore: "Run this in the project folder. Needs internet.", command: "cd \(quote(lock.map { FS.parent($0.path) } ?? project)) && \(cmd)", checks: checks)
        s.lastUsed = projectActivity(f)
        s.missingOriginals = missing
        return s
    }

    static func verdict(_ p: Contents.Proof) -> Check {
        if let u = p.unknown { return .caution("There is no checksum for \(u), so it cannot be compared with its original.") }
        if !p.missing.isEmpty { return .caution("\(p.missing.count) of \(p.packages) packages have not been compared with their originals yet, because npm no longer keeps a copy.") }
        if let d = p.different { return .caution("“\(d)” is not in the published package, or differs from it. It may be yours.") }
        return .pass(p.packages == 0 ? "It holds no packages of its own" : "Every file is identical to the published package (\(Fmt.count(p.packages)) compared)")
    }

    private func lockChecks(_ lock: String, tool: String, _ f: Folder) -> [Check] {
        guard let text = FS.text(lock) else { return [.caution("The lockfile could not be read.")] }
        let root = FS.parent(lock)
        var out: [Check] = []
        if tool == "npm" {
            guard let j = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return [.caution("The lockfile is not valid JSON.")] }
            let wanted = j["packages"] as? [String: [String: Any]] ?? [:]
            for (k, v) in wanted where k.contains("node_modules/") && v["link"] as? Bool != true && v["inBundle"] as? Bool != true {
                guard let r = v["resolved"] as? String else { out.append(.caution("The lockfile does not say where \(FS.name(k)) comes from.")); break }
                if r.hasPrefix("file:") {
                    let p = (root as NSString).appendingPathComponent(String(r.dropFirst(5)))
                    if !FS.exists(p) { out.append(.caution("\(FS.name(k)) was installed from a local file that is gone.")); break }
                } else if let u = URL(string: r), ["https", "git+https", "git+ssh"].contains(u.scheme ?? ""), let h = u.host {
                    if !Self.publicHosts.contains(h) { out.append(.caution("\(FS.name(k)) comes from \(h). Make sure you can still reach it.")); break }
                } else { out.append(.caution("\(FS.name(k)) comes from \(r.prefix(80)), which may not be reachable again.")); break }
            }
            // npm ci stops with an error when package.json and the lockfile disagree.
            func asks(_ d: [String: Any]?) -> [String: String] {
                ["dependencies", "devDependencies", "optionalDependencies"].reduce(into: [:]) { r, k in for (n, v) in d?[k] as? [String: Any] ?? [:] { r[n] = v as? String ?? "" } }
            }
            let own = (try? JSONSerialization.jsonObject(with: Data((FS.text(root + "/package.json") ?? "").utf8))) as? [String: Any]
            let member = wanted.first { k, v in
                guard !k.isEmpty, !k.contains("node_modules/"), k != "node_modules" else { return false }
                let j = (try? JSONSerialization.jsonObject(with: Data((FS.text(root + "/" + k + "/package.json") ?? "").utf8))) as? [String: Any]
                return j == nil || asks(j) != asks(v)
            }
            if let member { out.append(.caution("package.json of \(member.key) and the lockfile do not match, so “npm ci” would stop with an error.")) }
            if asks(own) != asks(wanted[""]) { out.append(.caution("package.json and the lockfile do not match, so “npm ci” would stop with an error.")) }
            // npm keeps one record for a whole workspace, at its root.
            guard !wanted.isEmpty, let have = Contents.npmRecord(root + "/node_modules/.package-lock.json") else { return out + [.caution("Could not match the installed packages against the lockfile.")] }
            let key = f.path == root + "/node_modules" ? "node_modules" : String(f.path.dropFirst(root.count + 1))
            let mine = have.filter { $0.key.hasPrefix(key + "/") }
            let differs = mine.filter { k, v in (v as? [String: Any])?["version"] as? String != wanted[k]?["version"] as? String || wanted[k] == nil }.map(\.key).sorted()
            if let d = differs.first { out.append(.caution("\(differs.count) installed package\(differs.count == 1 ? " differs" : "s differ") from the lockfile (\(FS.name(d))). A reinstall would not bring back the same version.")) }
            else { out.append(.pass("Every installed package is in the lockfile, in the same version")) }
            if let x = Contents.npmStranger(f, have: have, key: key) { out.append(.caution("“\(x)” was not put there by npm. It may be yours.")) }
            else { out.append(.pass("Every package in the folder was put there by npm")) }
        } else if tool == "pnpm" {
            if text.contains("file:") || text.contains("type: directory") || text.contains("type: git") || text.contains("directory:") { out.append(.caution("A package comes from a local folder or a git address. Make sure you can still reach it.")) }
            for l in text.split(separator: "\n") where l.contains("tarball:") {
                if let u = l.range(of: "http"), let h = URL(string: String(l[u.lowerBound...].prefix { !"},' \"".contains($0) }))?.host, !Self.publicHosts.contains(h) {
                    out.append(.caution("A package comes from \(h). Make sure you can still reach it.")); break
                }
            }
            do {
                func keys(_ t: String) -> Set<Substring> {
                    var on = false, r = Set<Substring>()
                    for l in t.split(separator: "\n") {
                        if l.first != " " { on = l.hasPrefix("packages:"); continue }
                        if on, l.hasPrefix("  "), !l.hasPrefix("   "), l.hasSuffix(":") { r.insert(l.dropFirst(2)) }
                    }
                    return r
                }
                if let i = FS.text(root + "/node_modules/.pnpm/lock.yaml") {
                    let extra = keys(i).subtracting(keys(text))
                    out.append(extra.isEmpty ? .pass("Every installed package is in the lockfile") : .caution("\(extra.count) installed packages are not in the lockfile."))
                } else { out.append(.caution("Could not match the installed packages against the lockfile.")) }
            }
        } else { out.append(.caution("diskSpacer cannot fully cross-check \(tool) lockfiles yet.")) }
        return out
    }
    static let publicHosts: Set<String> = ["registry.npmjs.org", "registry.yarnpkg.com", "codeload.github.com", "github.com", "npm.jsr.io"]

    /// pnpm links every package from .pnpm; a real folder or file at the top came from someone else.
    private func pnpmStranger(_ f: Folder) -> String? {
        f.tree.locked {
            if let x = f.node.files.first(where: { !$0.isSymlink && !Contents.nodeHidden.contains($0.name) }) { return x.name }
            for d in f.node.dirs where !Contents.nodeHidden.contains(d.name) {
                guard d.name.hasPrefix("@") else { return d.name }
                if let x = d.dirs.first { return d.name + "/" + x.name }
                if let x = d.files.first(where: { !$0.isSymlink && $0.name != ".DS_Store" }) { return d.name + "/" + x.name }
            }
            let store = f.node.dirs.first { $0.name == ".pnpm" }
            return store?.dirs.first { d in d.name != "node_modules" && !d.dirs.contains { $0.name == "node_modules" } }?.name
        }
    }

    /// When the project itself (not its generated folders) was last worked on.
    private func projectActivity(_ f: Folder) -> Int32 {
        guard let parent = f.tree.locked({ f.node.parent }) else { return Int32(clamping: FS.info(f.project)?.st_mtimespec.tv_sec ?? 0) }
        return f.tree.locked {
            var best: Int32 = parent.files.map(\.mtime).max() ?? 0
            for d in parent.dirs where !Self.folderNames.contains(d.name) { best = max(best, d.latest) }
            return best
        }
    }

    // MARK: Rust, Swift, web

    private func cargoTarget(_ f: Folder) -> Suggestion? {
        let project = f.project
        guard FS.isFile(project + "/Cargo.toml"), FS.exists(f.path + "/CACHEDIR.TAG") || FS.exists(f.path + "/.rustc_info.json") else { return nil }
        var checks: [Check] = [.pass("Cargo marked this folder as its own cache")]
        checks.append(FS.isFile(project + "/Cargo.lock") ? .pass("Cargo.lock pins the exact versions") : .caution("No Cargo.lock, so a rebuild may use newer packages."))
        // Only profile folders count, recognised by cargo's own fingerprints. Everything else in target (documentation,
        // packages, benchmark history, things people put there) is left where it is.
        func isProfile(_ d: DirNode) -> Bool { d.dirs.contains { $0.name == ".fingerprint" } }
        var profiles: [Folder] = [], own: [String] = [], left: [String] = []
        f.tree.locked {
            for d in f.node.dirs {
                let p = f.path + "/" + d.name
                if isProfile(d) { profiles.append(Folder(tree: f.tree, node: d, path: p)); own.append(d.name) }
                else if !d.dirs.isEmpty, d.dirs.allSatisfy(isProfile), d.files.allSatisfy({ ["CACHEDIR.TAG", ".DS_Store"].contains($0.name) }) {
                    profiles += d.dirs.map { Folder(tree: f.tree, node: $0, path: p + "/" + $0.name) }; own.append(d.name)
                } else { left.append(d.name) }
            }
            left += f.node.files.map(\.name).filter { !["CACHEDIR.TAG", ".rustc_info.json", ".rustdoc_fingerprint.json", ".future-incompat-report.json", ".cargo-lock", ".DS_Store"].contains($0) }
        }
        guard !own.isEmpty else { return nil }
        if !left.isEmpty { checks.append(.pass("Leaves “\(left.sorted().joined(separator: "”, “"))” alone")) }
        if let x = profiles.lazy.compactMap({ p in Contents.cargoProfile(p).map { p.name + "/" + $0 } }).first { checks.append(.caution("Contains “\(x)”, which is not part of cargo’s normal output. It may be yours.")) }
        else { checks.append(.pass("Every file there is of a kind cargo writes")) }
        if let from = Contents.cargoSource(FS.text(project + "/Cargo.lock") ?? "") { checks.append(.caution("A package comes from \(from). Make sure you can still reach it.")) }
        if let gone = Contents.cargoProblem(project) { checks.append(.caution("Cannot be rebuilt as is: \(gone).")) } else { checks.append(.pass("The source code it was built from is there")) }
        if let r = nestedRepo(f, except: ["build", "deps", "doc"]) { checks.append(.caution("Contains a git repository: \(r.dropFirst(f.path.count + 1))")) }
        var s = make(f, rule: "cargo", .builds, tier: .safe, what: "Compiled Rust output for “\(FS.name(project))”, including finished programs that a rebuild recreates.",
                     restore: "The next build recreates it. A full rebuild can take several minutes.", command: "cd \(quote(project)) && cargo build --release", checks: checks)
        s.paths = own.sorted().map { f.path + "/" + $0 }
        if !left.isEmpty { s.title = "target (cargo’s part)" }
        s.lastUsed = projectActivity(f)
        return s
    }

    /// These folders can hold copies of any kind of file, so nothing in them can be told apart from the person's own by name.
    private static let cannotProve = Check.caution("Build output, usually fine to remove. diskSpacer cannot prove that nothing of yours is in it.")

    private func swiftBuild(_ f: Folder) -> Suggestion? {
        guard FS.isFile(f.project + "/Package.swift") else { return nil }
        let names = Set(f.topNames())
        guard names.contains("workspace-state.json") || names.contains("build.db") || names.contains("debug.yaml") || names.contains("release.yaml") || names.contains("out") else { return nil }
        var checks: [Check] = [.pass("Created by Swift for the package next to it")]
        let odd = Contents.top(f) { n, isDir in
            Contents.matches(n, /artifacts|checkouts|repositories|prebuilts|plugins|index-build|debug|release|out|[\w]+-apple-macosx[\d.]*|workspace-state\.json|build\.db.*|(?:debug|release|plugin-tools)\.yaml|manifest\.pif|\.lock|CACHEDIR\.TAG|\.buildSystem_\w+/)
        }
        let subs = f.tree.locked { f.node.dirs.map(\.name) }.filter { !["artifacts", "checkouts", "repositories", "prebuilts"].contains($0) }
        if let x = odd ?? Contents.appleBuild(f, under: subs) { checks.append(.caution("Contains “\(x)”, which Swift did not create. It may be yours.")) }
        
        if let x = Contents.editedCheckout(f.path + "/checkouts") { checks.append(.caution("The downloaded package “\(x)” has changes that exist only here.")) }
        if let gone = Contents.swiftProblem(f.project) { checks.append(.caution("Cannot be rebuilt as is: \(gone).")) } else { checks.append(.pass("The source code it was built from is there")) }
        checks.append(Self.cannotProve)
        var s = make(f, rule: "swift", .builds, tier: .safe, what: "Compiled Swift output for “\(FS.name(f.project))”.", restore: "The next build recreates it.",
                     command: "cd \(quote(f.project)) && swift build", checks: checks)
        s.lastUsed = projectActivity(f)
        return s
    }

    private func webBuild(_ f: Folder) -> Suggestion? {
        guard let pkg = FS.text(f.project + "/package.json") else { return nil }
        let names = Set(f.topNames())
        let (ok, tool): (Bool, String) = switch f.name {
        case ".next": (pkg.contains("\"next\"") && !names.isDisjoint(with: ["cache", "BUILD_ID", "dev", "trace", "server"]), "Next.js")
        case ".nuxt": (pkg.contains("nuxt"), "Nuxt")
        case ".svelte-kit": (pkg.contains("@sveltejs/kit"), "SvelteKit")
        case ".turbo": (true, "Turborepo")
        case ".angular": (pkg.contains("@angular"), "Angular")
        default: (pkg.contains("parcel"), "Parcel")
        }
        guard ok else { return nil }
        var checks: [Check] = [.pass("\(tool) creates this folder itself"), .pass("The project’s package.json uses \(tool)")]
        if f.name == ".next", !Contents.hasSource(f.project, in: ["app", "pages", "src/app", "src/pages"], exts: ["js", "jsx", "ts", "tsx", "mdx"]) {
            checks.append(.caution("The source code is not here, so this may be the only copy of the site."))
        }
        checks.append(Self.cannotProve)
        var s = make(f, rule: "web", .builds, tier: .safe, what: "\(tool) build output and cache for “\(FS.name(f.project))”.",
                     restore: "The next build or dev start recreates it.", command: f.name == ".turbo" ? nil : "cd \(quote(f.project)) && npm run build", checks: checks)
        s.lastUsed = projectActivity(f)
        return s
    }

    // MARK: Python

    private func pycache(_ f: Folder) -> Suggestion? {
        let entries = f.topNames().filter { $0 != ".DS_Store" }
        guard f.tree.locked({ f.node.dirs.isEmpty }), !entries.isEmpty, entries.allSatisfy({ n in [".pyc", ".nbi", ".nbc"].contains { n.hasSuffix($0) } }) else { return nil }
        let sources = Set(FS.list(f.project))
        for e in entries {
            let base = e.split(separator: ".").first.map(String.init) ?? e
            if !sources.contains(base + ".py") { return nil } // compiled file may be the only copy left
        }
        return make(f, rule: "pycache", .builds, tier: .safe, what: "Python’s compiled copies of the .py files next to them.",
                    restore: "Python recreates them the next time the code runs.", checks: [.pass("Every compiled file still has its .py source")])
    }

    private func toolCache(_ f: Folder) -> Suggestion? {
        guard FS.exists(f.path + "/CACHEDIR.TAG") || FS.exists(f.path + "/.gitignore") else { return nil }
        let known: Regex<Substring> = switch f.name {
        case ".pytest_cache": /README\.md|CACHEDIR\.TAG|\.gitignore|v\/cache\/(?:nodeids|lastfailed|stepwise)/
        case ".mypy_cache": /CACHEDIR\.TAG|\.gitignore|missing_stubs|\d+\.\d+\/(?:.+\.(?:data|meta|deps)\.(?:json|ff)|cache\.(?:\d+\.)?db|@\w+\.json)/
        default: /CACHEDIR\.TAG|\.gitignore|\d+\.\d+\.\d+\/[0-9]+/
        }
        let odd = Contents.paths(f, known)
        return make(f, rule: "pytool", .builds, tier: .safe, what: "Cache of a Python test or lint tool.", restore: "Recreated on the next run.",
                    checks: [.pass("The tool marked this folder as its own cache"), odd.map { .caution("Contains “\($0)”, which the tool did not create. It may be yours.") } ?? .pass("Every file there is of a kind the tool writes")])
    }

    private func venv(_ f: Folder) -> Suggestion? {
        guard let env = PythonEnv(path: f.path) else { return nil }
        var checks: [Check] = []
        var command: String?
        let v = env.versionShort
        let cover = env.coverage(project: f.project)
        switch cover {
        case .locked(let file, let cmd): checks.append(.pass("\(file) pins every installed package")); command = "cd \(quote(f.project)) && \(cmd)"
        case .listed(let file):
            checks.append(.pass("\(file) pins every installed package"))
            command = "cd \(quote(f.project)) && python\(v) -m venv \(f.name) && \(f.name)/bin/pip install -r \(file)"
        case .partial(let file, let missing):
            checks.append(.caution("\(missing.count) installed package\(missing.count == 1 ? " is" : "s are") not in \(file): \(missing.prefix(4).joined(separator: ", "))\(missing.count > 4 ? "…" : "")"))
        case .loose(let file, let names):
            checks.append(.caution("\(file) does not guarantee the installed version of \(names.prefix(4).joined(separator: ", "))\(names.count > 4 ? " and \(names.count - 4) more" : ""), so a reinstall may differ."))
        case .unverified(let file): checks.append(.caution("\(file) has not been checked against the package index yet."))
        case .none: checks.append(.caution("No requirements file, so there is no record of what was installed."))
        }
        for l in env.localOnly(project: f.project) { checks.append(.caution("\(l) was installed from a folder or file on this Mac, so the command would not bring it back.")) }
        let known: Set<String> = ["bin", "lib", "lib64", "include", "share", "etc", "pyvenv.cfg", ".gitignore", ".lock", "CACHEDIR.TAG", ".DS_Store", "man", "doc"]
        let odd = f.topNames().filter { !known.contains($0) }
        checks.append(odd.isEmpty ? .pass("Holds nothing except installed packages") : .caution("Also contains “\(odd[0])”, which is not part of a normal environment."))
        if let n = env.nameless.first { checks.append(.caution("The details of \(n) are missing, so it cannot be compared with any list.")) }
        if let i = env.otherIndex(project: f.project, home: home) { checks.append(.caution("Packages come from another place than the public index (\(i)). Make sure you can still reach it.")) }
        // Reading every byte takes a moment, so it is done only when the rest is fine.
        let files = env.compare(f, everyByte: checks.allSatisfy { $0.state == .pass })
        if let x = files.stranger { checks.append(.caution("“\(x)” does not belong to any installed package. It may be yours.")) } else { checks.append(.pass("Every file belongs to an installed package")) }
        if let e = files.edited { checks.append(.caution("“\(e)” is no longer as it was installed. It may be a hand-made fix.")) } else { checks.append(.pass("Every package file still has the checksum it was installed with")) }
        if let r = nestedRepo(f) { checks.append(.caution("Contains a git repository: \(r.dropFirst(f.path.count + 1))")) }
        var s = make(f, rule: "venv", .packages, title: "\(f.name) (Python \(v))", tier: .safe, what: "Python packages installed for “\(FS.name(f.project))”: \(env.packages.count) of them.",
                     restore: command == nil ? "Create a requirements file first. Then the environment can be rebuilt." : "Run this in Terminal. Needs internet.", command: command, checks: checks)
        switch cover { case .none, .partial, .loose, .unverified: s.canWriteRequirements = !env.packages.isEmpty; default: break }
        s.lastUsed = projectActivity(f)
        return s
    }

    // MARK: Video

    /// Previews and real footage are the same kind of file, so no check can tell them apart.
    private static let lookFirst = Check.caution("Previews and your own clips are both ordinary video files. Look inside before you remove this.")

    private func finalCut(_ f: Folder) -> Suggestion? {
        guard f.path.contains(".fcpbundle/") else { return nil }
        return make(f, rule: "fcp", .video, title: "Final Cut render files", tier: .safe, what: "Previews Final Cut Pro rendered inside a library. Your media and edits are stored elsewhere in the library.",
                    restore: "Final Cut Pro renders them again when needed.", checks: [.pass("Inside a Final Cut library, in the folder reserved for renders"), Self.lookFirst])
    }

    private func videoCache(_ f: Folder, _ title: String, allowed: Set<String>, _ restore: String) -> Suggestion? {
        var odd: String?
        f.walk { d, _ in
            for x in d.files where !x.name.hasPrefix(".") && !allowed.contains((x.name as NSString).pathExtension.lowercased()) { odd = x.name }
            return odd == nil
        }
        return make(f, rule: "videocache", .video, title: title, tier: .safe, what: "Preview renders the editor made for smooth playback.", restore: restore,
                    checks: [odd == nil ? .pass("Holds only kinds of files the editor writes") : .caution("Also contains “\(odd!)”."), Self.lookFirst])
    }

    private func manim(_ f: Folder) -> Suggestion? {
        var ok = true, list = false
        f.walk { d, _ in
            for x in d.files where !x.name.hasPrefix(".") {
                if x.name == "partial_movie_file_list.txt" { list = true } else if !x.name.hasSuffix(".mp4") && !x.name.hasSuffix(".mov") && !x.name.hasSuffix(".webm") { ok = false }
            }
            return true
        }
        guard ok, list else { return nil }
        let final = FS.list(f.project).contains { $0.hasSuffix(".mp4") || $0.hasSuffix(".mov") || $0.hasSuffix(".webm") }
        return make(f, rule: "manim", .video, title: "Manim partial clips", tier: .safe, what: "Short clips Manim joins into the finished video.",
                    restore: "Render the scene again with manim.", checks: [final ? .pass("The finished video is right next to it") : .caution("The finished video is not next to it."), Self.lookFirst])
    }

    private func blender(_ f: Folder) -> Suggestion? {
        make(f, rule: "blend", .video, title: "Blender simulation cache", tier: .review, what: "Baked physics from a .blend file.", restore: "Bake the simulation again in Blender. This can take hours.",
             checks: [.caution("Baking again can take hours and the result may differ slightly.")])
    }

    private func outputs(_ f: Folder) -> Suggestion? {
        let k = f.tree.locked { f.node.kinds }
        let total = f.alloc
        let media = k[Int(Kind.video.rawValue)] + k[Int(Kind.image.rawValue)] + k[Int(Kind.audio.rawValue)]
        let p = f.project
        if case .tracked = Git.tracking(f.path) { return nil }
        var s: Suggestion
        if media * 10 >= total * 6, total > 5_000_000 {
            s = make(f, rule: "renders", .video, title: "\(f.name) (rendered media)", tier: .review, what: "Images, audio or video that a project seems to have rendered.",
                     restore: "Render again from the project, if its sources are still complete.", checks: [.caution("These may be your finished files. Keep a copy of anything you still need.")])
        } else if f.name != "renders", ["package.json", "Cargo.toml", "pyproject.toml", "CMakeLists.txt", "Makefile", "Package.swift", "setup.py"].contains(where: { FS.isFile(p + "/" + $0) }) || FS.list(p).contains(where: { $0.hasPrefix("Makefile") }) {
            s = make(f, rule: "buildout", .builds, tier: .review, what: "Looks like finished build output of “\(FS.name(p))”.", restore: "Run the project’s build again.",
                     checks: [.caution("Build folders sometimes hold installers or files put there by hand. Look inside first.")])
        } else { return nil }
        s.weak = true
        return s
    }

    // MARK: Git

    private func git(_ f: Folder) -> Suggestion? {
        let repo = f.project
        guard FS.isFile(f.path + "/HEAD"), FS.isRealDir(f.path + "/objects") else { return nil }
        let g = GitOps(repo: repo)
        let size = f.alloc
        let saving = size >= 80_000_000 ? size - g.currentVersionSize() : 0
        if saving >= 40_000_000, let checks = g.trimChecks() {
            let origin = g.originDescription
            var s = make(f, rule: "gittrim", .git, title: "\(FS.name(repo)): old versions", tier: .review, what: "\(g.commitCount) saved versions of “\(FS.name(repo))”, all of them also stored at \(origin).",
                         restore: "Run this in the project folder to download the full history again.", command: "cd \(quote(repo)) && git fetch --unshallow --tags", checks: checks + [.caution("You will not see older versions offline. The current version and your files stay exactly as they are.")])
            s.action = .gitTrim; s.location = FS.tilde(repo)
            s.reclaim = saving
            return s
        }
        let c = g.objectCounts()
        if (c.looseBytes >= 20_000_000 || c.packs >= 10) && g.compactBlocker() == nil {
            var s = make(f, rule: "gitpack", .git, title: "\(FS.name(repo)): unpacked history", tier: .review, what: "\(Fmt.count(c.loose)) loose history files that git can pack together. Nothing is deleted and every version stays.",
                         restore: "Nothing to restore. All versions remain available.", checks: [.pass("Lossless: every object is kept, even unreachable ones"), .pass("Checked by git before and after"), .caution("The saving is only known afterwards. Photos and videos barely shrink.")])
            s.action = .gitCompact; s.location = FS.tilde(repo); s.reclaim = 0
            return s
        }
        return nil
    }

    // MARK: Fixed places in the home folder

    struct HomeRule { let id: String; let title: String; let category: Category; let tier: Tier; let what: String; let restore: String; let command: String?; let caution: String? }

    private static let fixed: [String: HomeRule] = {
        func safe(_ title: String, _ what: String, _ restore: String, _ cmd: String? = nil, _ c: Category = .caches) -> HomeRule {
            HomeRule(id: "home.fixed", title: title, category: c, tier: .safe, what: what, restore: restore, command: cmd, caution: nil)
        }
        // Known caches whose contents cannot be checked file by file.
        func ask(_ title: String, _ what: String, _ restore: String, _ cmd: String? = nil, _ c: Category = .caches) -> HomeRule {
            HomeRule(id: "home.fixed", title: title, category: c, tier: .review, what: what, restore: restore, command: cmd, caution: "A known cache, but diskSpacer cannot check that nothing else was put there. Private sources must still be reachable.")
        }
        let again = "Downloaded again automatically when needed. Needs internet."
        return [
            ".npm/_cacache": safe("npm download cache", "Copies of packages npm has downloaded before.", again),
            ".npm/_npx": safe("npx tools", "Tools that were run once with npx.", again),
            "Library/Caches/pip": safe("pip download cache", "Copies of Python packages pip has downloaded before.", again),
            "Library/Caches/Homebrew": safe("Homebrew downloads", "Installers of Homebrew tools. The installed tools are not affected.", again),
            "Library/Caches/pnpm": safe("pnpm metadata cache", "Package information pnpm looked up before.", again),
            "Library/Caches/Yarn": ask("Yarn download cache", "Copies of packages Yarn has downloaded before.", again),
            ".cache/uv": ask("uv package cache", "Python packages uv keeps to make installs fast. Existing environments keep working.", again),
            "Library/Caches/ms-playwright": safe("Playwright browsers", "Test browsers downloaded by Playwright.", "Run this in a project that uses Playwright. Needs internet.", "npx playwright install"),
            ".cache/puppeteer": ask("Puppeteer browsers", "Test browsers downloaded by Puppeteer.", "Run this in a project that uses Puppeteer. Needs internet.", "npx puppeteer browsers install"),
            "Library/Caches/node-gyp": safe("node-gyp headers", "Headers used when compiling Node add-ons.", again),
            "Library/Caches/electron": ask("Electron downloads", "Electron installers used when building apps.", again),
            "Library/Caches/Cypress": ask("Cypress app", "The Cypress test runner.", "Run this in a project that uses Cypress. Needs internet.", "npx cypress install"),
            "Library/Caches/go-build": ask("Go build cache", "Compiled Go packages.", "Rebuilt by the next go build."),
            "Library/Caches/CocoaPods": ask("CocoaPods cache", "Pods downloaded before.", again),
            "Library/Caches/org.swift.swiftpm": ask("Swift package cache", "Swift packages downloaded before.", again),
            ".cargo/registry/cache": safe("Cargo crate downloads", "Rust packages cargo has downloaded.", again),
            ".cargo/registry/src": safe("Cargo crate sources", "Unpacked copies of downloaded Rust packages.", again),
            ".cargo/git/db": ask("Cargo git downloads", "Git repositories cargo has downloaded.", again),
            ".cargo/git/checkouts": ask("Cargo git checkouts", "Unpacked copies of git packages.", again),
            ".gradle/caches": ask("Gradle cache", "Libraries Gradle has downloaded.", again),
            "Library/Developer/CoreSimulator/Caches": ask("Simulator caches", "Temporary files of the iPhone simulator.", "Recreated when a simulator starts.", nil, .devices),
            "Library/Caches/Google/Chrome": safe("Chrome web cache", "Web pages and pictures Chrome keeps to load faster. Logins, history and bookmarks are stored elsewhere.", "Chrome fills it again as you browse."),
            "Library/Caches/Firefox": ask("Firefox web cache", "Web pages and pictures Firefox keeps to load faster. Logins, history and bookmarks are stored elsewhere.", "Firefox fills it again as you browse."),
            "Library/Application Support/Adobe/Common/Media Cache Files": ask("Adobe media cache", "Conformed audio and video that Premiere Pro and After Effects rebuild on their own.", "Rebuilt when you open a project.", nil, .video),
            "Library/Application Support/Adobe/Common/Media Cache": ask("Adobe media cache index", "Index of the Adobe media cache.", "Rebuilt when you open a project.", nil, .video),
            "Library/Application Support/Adobe/Common/Peak Files": ask("Adobe audio waveforms", "Waveform pictures of your audio clips.", "Redrawn when you open a project.", nil, .video),
        ]
    }()

    func homeRule(_ path: String) -> HomeRule? {
        guard path.hasPrefix(home + "/") else { return nil }
        let rel = String(path.dropFirst(home.count + 1))
        if let r = Self.fixed[rel] { return r }
        let parent = FS.parent(rel), name = FS.name(rel)
        func review(_ id: String, _ title: String, _ c: Category, _ what: String, _ restore: String, _ caution: String, _ cmd: String? = nil) -> HomeRule {
            HomeRule(id: "home." + id, title: title, category: c, tier: .review, what: what, restore: restore, command: cmd, caution: caution)
        }
        switch parent {
        case "Library/Developer/Xcode/DerivedData":
            return HomeRule(id: "home.derived", title: name.split(separator: "-").dropLast().joined(separator: "-").nonEmpty ?? name, category: .builds, tier: .safe, what: "Xcode’s build files and index for one project.",
                            restore: "Xcode recreates it on the next build.", command: nil, caution: nil)
        case "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/Xcode/watchOS DeviceSupport", "Library/Developer/Xcode/tvOS DeviceSupport":
            return review("devsupport", name, .devices, "Debug files Xcode copied from a connected device.", "Connect the device and Xcode copies them again.", "Only comes back if the device still runs this exact system version.")
        case "Library/Developer/CoreSimulator/Devices":
            guard name.count == 36 else { return nil }
            let info = NSDictionary(contentsOfFile: path + "/device.plist")
            let runtime = (info?["runtime"] as? String)?.components(separatedBy: "SimRuntime.").last?.split(separator: "-") ?? []
            let version = runtime.isEmpty ? "" : runtime[0] + " " + runtime.dropFirst().joined(separator: ".")
            return review("simulator", [(info?["name"] as? String) ?? "Simulator", version].joined(separator: " ").trimmingCharacters(in: .whitespaces), .devices, "A simulated device, with the apps and data installed on it.", "Create a new simulator in Xcode. Data inside it does not come back.", "Apps and test data inside this simulator are lost.")
        case ".cache/huggingface/hub":
            for (pre, word) in [("models--", "model"), ("datasets--", "dataset")] where name.hasPrefix(pre) {
                let id = name.dropFirst(pre.count).replacingOccurrences(of: "--", with: "/")
                return review("hf", id, .models, "An AI \(word) downloaded from Hugging Face.", "Downloaded again the next time a program asks for it.", "Programs that use this \(word) stop working offline, and the publisher could remove it.", "hf download \(id)" + (word == "dataset" ? " --repo-type dataset" : ""))
            }
            return nil
        case "Library/Caches":
            if name.hasPrefix("com.apple.") || ["CloudKit", "GeoServices", "Google", "Animoji", "PassKit", "FamilyCircle"].contains(name) || name.lowercased().contains("diskspacer") { return nil }
            return review("appcache", "\(name) cache", .caches, "Files the app “\(name)” stored in the system’s cache folder.", "Apps are expected to recreate their cache.", "diskSpacer does not know this app, so it cannot promise that everything is recreated.")
        case ".cache":
            if ["uv", "huggingface", "puppeteer"].contains(name) { return nil }
            return review("toolcache", "\(name) cache", .caches, "Files the tool “\(name)” stored in your cache folder.", "Tools are expected to recreate their cache.", "diskSpacer does not know this tool, so it cannot promise that everything is recreated.")
        default: break
        }
        if rel == ".ollama/models" { return review("ollama", "Ollama models", .models, "All AI models downloaded with Ollama.", "Download each model again.", "Removes every Ollama model at once. To remove just one, use “ollama rm”.", "ollama pull <model>") }
        return nil
    }

    private func home(_ f: Folder, _ h: HomeRule) -> Suggestion? {
        var checks: [Check] = []
        if let c = h.caution { checks.append(.caution(c)) } else { checks.append(.pass("A known cache folder that its tool refills by itself")) }
        if f.name == "uv", let t = FS.text(home + "/.config/uv/uv.toml"), t.contains("symlink") { checks.append(.caution("uv is set to link environments to this cache, so they would break.")) }
        if h.id == "home.derived" { checks += derived(f) }
        else if h.tier == .safe, let x = Contents.homeCache(String(f.path.dropFirst(home.count + 1)), f) { checks.append(.caution("Contains “\(x)”, which the tool did not create. It may be yours.")) }
        else if h.tier == .safe { checks.append(.pass("Every file in it follows the tool’s own naming")) }
        var missing: [Original] = []
        if f.path == home + "/.npm/_npx", checks.allSatisfy({ $0.state == .pass }) {
            var all = Contents.Proof()
            for d in f.tree.locked({ f.node.dirs }) {
                let p = f.path + "/" + d.name + "/node_modules"
                guard let n = f.tree.locked({ d.dirs.first { $0.name == "node_modules" } }), let have = Contents.npmRecord(p + "/.package-lock.json") else { continue }
                let one = Contents.npmProof(Folder(tree: f.tree, node: n, path: p), have: have, key: "node_modules", home: home)
                all.packages += one.packages; all.missing += one.missing; all.unknown = all.unknown ?? one.unknown; all.different = all.different ?? one.different
            }
            missing = all.missing
            checks.append(Self.verdict(all))
        }
        var s = make(f, rule: h.id, h.category, title: h.title, tier: h.tier, what: h.what, restore: h.restore, command: h.command, checks: checks)
        s.missingOriginals = missing
        return s
    }

    private func derived(_ f: Folder) -> [Check] {
        var out: [Check] = []
        if ["ModuleCache.noindex", "SDKExplicitPrecompiledModules", "SDKStatCaches.noindex", "SymbolCache.noindex"].contains(f.name) {
            return [Contents.xcodeShared(f).map { .caution("Contains “\($0)”, which Xcode did not create.") } ?? .pass("Holds only compiled system modules, shared by all projects")]
        }
        out.append(Self.cannotProve)
        let place = NSDictionary(contentsOfFile: f.path + "/info.plist")?["WorkspacePath"] as? String
        if let place, FS.exists(place) { out.append(.pass("Its project is still at \(FS.tilde(place))")) }
        else { out.append(.caution(place == nil ? "Does not look like a normal Xcode build folder." : "Its project \(FS.name(place!)) is gone, so Xcode cannot build it again.")) }
        let odd = Contents.top(f) { n, _ in
            Contents.matches(n, /Build|Index|Logs|Localization|TextIndex|SourcePackages|info\.plist|scm\.plist|OpenQuickly-.+|SymbolCache|.+\.noindex|SDKExplicitPrecompiledModules|CachedPackageManifests|BuildDatabase/)
        }
        if let x = odd ?? Contents.appleBuild(f, under: ["Build"]) { out.append(.caution("Contains “\(x)”, which Xcode did not create. It may be yours.")) }
        
        if let x = Contents.editedCheckout(f.path + "/SourcePackages/checkouts") { out.append(.caution("The downloaded package “\(x)” has changes that exist only here.")) }
        if FS.list(f.path + "/Logs/Test").contains(where: { $0.hasSuffix(".xcresult") }) { out.append(.caution("Contains test results, which Xcode cannot recreate.")) }
        return out
    }

    // MARK: Whole-tree rules, run once the scan is done

    /// Old installers and numbered picture sequences.
    public func leftovers(tree: FileTree) -> [Suggestion] {
        var out: [Suggestion] = []
        var found: [(DirNode, FileEntry)] = [], sequences: [DirNode] = []
        tree.locked {
            var stack = [tree.root]
            while let d = stack.popLast() {
                if d.context != .none { continue }
                for c in d.dirs where !c.name.hasPrefix(".") && c.name != "Library" && !c.name.hasSuffix(".app") && !c.name.hasSuffix(".photoslibrary") { stack.append(c) }
                for f in d.files where f.alloc >= 20_000_000 && ["dmg", "pkg", "xip", "iso"].contains((f.name as NSString).pathExtension.lowercased()) { found.append((d, f)) }
                if d.dirs.isEmpty, d.files.count >= 60, d.kinds[Int(Kind.image.rawValue)] * 10 >= d.alloc * 9, d.alloc > 20_000_000 { sequences.append(d) }
            }
        }
        for (d, f) in found {
            let dir = tree.locked { tree.path(of: d) }
            let path = FileTree.join(dir, f.name)
            guard FS.isInside(path, home), !dir.contains("/dist") else { continue }
            var s = Suggestion(id: path, paths: [path], rule: "installer", category: .leftovers, title: f.name, location: FS.tilde(dir), tier: .review, what: "An installer or disk image.",
                               restore: "Download it again from where you got it.", command: nil, checks: [.caution("Make sure the app is installed, or that you can download this again.")],
                               alloc: f.alloc, reclaim: tree.reclaimable(paths: [path]), lastUsed: f.mtime)
            if let who = inUse.user(of: path, project: nil) { s.checks.append(.caution("In use right now by \(who).")) }
            out.append(s)
        }
        for d in sequences {
            let names = tree.locked { d.files.map(\.name).filter { !$0.hasPrefix(".") } }
            // e.g. frame_0001.png … frame_0420.png
            let stems = Set(names.map { $0.replacing(/\d+(?=\.[^.]+$)/, with: "#") })
            guard stems.count == 1, stems.first!.contains("#") else { continue }
            let path = tree.locked { tree.path(of: d) }
            if case .tracked = Git.tracking(path) { continue }
            let (a, l) = tree.locked { (d.alloc, d.latest) }
            out.append(Suggestion(id: path, paths: [path], rule: "frames", category: .video, title: "\(FS.name(path)) (\(Fmt.count(names.count)) frames)", location: FS.tilde(FS.parent(path)), tier: .review,
                                  what: "Numbered pictures, most likely the single frames of a video.", restore: "Render the video again, or extract the frames from it.", command: nil,
                                  checks: [.caution("Could also be a numbered photo series. Look inside first.")], alloc: a, reclaim: tree.reclaimable(paths: [path]), lastUsed: l, weak: true))
        }
        return out
    }

    /// Scans one folder afresh and judges it again. Used right before anything is removed.
    public func recheck(_ path: String) -> Suggestion? {
        guard let tree = FileTree.read(path) else { return nil }
        return evaluate(tree: tree, node: tree.root, path: path)
    }

    /// Judges a suggestion again from scratch. Returns why it no longer holds, or nil if it does.
    public func objection(to s: Suggestion) -> String? {
        let roots = s.id.hasPrefix("/") ? [s.id] : s.paths
        for r in roots {
            guard FS.exists(r) else { return "It no longer exists." }
            guard let now = recheck(r) else { return "It no longer looks like something that can be recreated." }
            if now.tier != .safe { return now.cautions.first ?? "It no longer passes every check." }
            if s.id.hasPrefix("/"), !Set(s.paths).isSubset(of: now.paths) { return "Its contents changed since the scan." }
        }
        return nil
    }

    func quote(_ p: String) -> String { p.contains(where: { " '\"()&$;".contains($0) }) ? "'" + p.replacingOccurrences(of: "'", with: "'\\''") + "'" : p }
}

extension String { var nonEmpty: String? { isEmpty ? nil : self } }

extension FileTree {
    /// Scans one folder and waits for the result.
    public static func read(_ path: String) -> FileTree? {
        let sc = Scanner(path: path)
        guard sc.tree.rootPath == path else { return nil }
        let done = DispatchSemaphore(value: 0)
        sc.onFinish = { _ in done.signal() }
        sc.start()
        done.wait()
        return sc.tree
    }
}
