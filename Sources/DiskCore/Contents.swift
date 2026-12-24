import Foundation

/// Checks that a folder holds only what its tool is known to create.
/// These are lists of what is allowed. Anything not listed counts as the person's own, so a gap in a list
/// moves an item to "your call" and never the other way round.
enum Contents {
    typealias Folder = Rules.Folder

    static func ext(_ n: String) -> String { (n as NSString).pathExtension.lowercased() }
    static func matches(_ n: String, _ r: Regex<Substring>) -> Bool { n.wholeMatch(of: r) != nil }
    private static func cut(_ p: String, _ f: Folder) -> String { String(p.dropFirst(f.path.count + 1)) }

    /// First entry directly inside the folder that is not expected there.
    static func top(_ f: Folder, _ ok: (_ name: String, _ isDir: Bool) -> Bool) -> String? {
        f.tree.locked {
            f.node.files.first { $0.name != ".DS_Store" && !ok($0.name, false) }?.name ?? f.node.dirs.first { !ok($0.name, true) }?.name
        }
    }

    /// First file anywhere below that is not expected. `skip` names folders that are judged in another way.
    static func deep(_ f: Folder, skip: (String) -> Bool = { _ in false }, _ ok: (_ file: FileEntry, _ dir: String) -> Bool) -> String? {
        // Names are copied first and judged afterwards, so the window never waits for the judging.
        var all: [(FileEntry, String)] = []
        f.walk { d, p in
            if d !== f.node && skip(d.name) { return false }
            for x in d.files where x.name != ".DS_Store" { all.append((x, p)) }
            return true
        }
        return all.first { !ok($0.0, $0.1) }.map { cut($0.1 + "/" + $0.0.name, f) }
    }

    /// First file whose path below the folder does not match. Every file has to match in full.
    static func paths(_ f: Folder, _ r: Regex<Substring>) -> String? { deep(f) { x, dir in matches(cut(dir + "/" + x.name, f), r) } }

    /// First file touched in any way after the tool wrote its "finished" mark.
    static func after(_ mark: String, _ f: Folder) -> String? {
        guard let m = f.tree.locked({ f.node.files.first { $0.name == mark } }) else { return "files without the mark of a finished download" }
        let end = max(m.mtime, m.changed) &+ 5
        return deep(f) { x, _ in x.name == "DEPENDENCIES_VALIDATED" || x.mtime <= end && x.created <= end && x.changed <= end }
    }

    // MARK: Compilers

    private static let compiled: Set<String> = ["", "o", "d", "dia", "swiftdeps", "swiftmodule", "swiftdoc", "swiftsourceinfo", "swiftconstvalues", "swiftfilelist", "swiftconstvaluesfilelist", "linkfilelist",
        "dependencymetadatafilelist", "dependencystaticmetadatafilelist", "stringsdata", "msgpack", "hmap", "xcent", "der", "dep", "dat", "car", "priors", "plist", "plist_thinned", "pcm", "pch", "timestamp", "modulemap",
        "modulevalidation", "sdkstatcache", "h", "a", "dylib", "resp", "tbd", "bc", "abi", "v1", "shared"]
    private static let wrappers: Set<String> = ["app", "appex", "bundle", "framework", "xctest", "dsym", "swiftmodule", "xpc", "docc"]

    /// Something in the output of Apple's build system that stands out. A hint only: these folders are never rated safe.
    static func appleBuild(_ f: Folder, under subs: [String]) -> String? {
        for s in subs {
            guard let n = f.tree.locked({ f.node.dirs.first { $0.name == s } }) else { continue }
            let g = Folder(tree: f.tree, node: n, path: f.path + "/" + s)
            if let x = deep(g, skip: { wrappers.contains(ext($0)) || $0.hasSuffix(".noindex") && $0 != "Intermediates.noindex" }, { x, dir in
                let e = ext(x.name)
                if compiled.contains(e) || e.hasPrefix("swiftinterface-") { return true }
                // The build system writes a few general file types, but only into its own intermediate folders.
                let own = cut(dir + "/x", f).split(separator: "/").dropLast().contains { $0 == "Intermediates.noindex" || $0.hasSuffix(".build") }
                return own && ["json", "txt", "yaml", "yml", "db", "swift", "png", "strings", "log", "c", "m", "xcfilelist"].contains(e)
            }) { return s + "/" + x }
        }
        return nil
    }

    /// Entry of a cargo profile folder (debug, release) that cargo did not write.
    static func cargoProfile(_ f: Folder) -> String? {
        let locks: Set<String> = [".cargo-lock", ".cargo-artifact-lock", ".cargo-build-lock"], dirs: Set<String> = [".fingerprint", "build", "deps", "examples", "incremental"]
        let built = Set(f.tree.locked { f.node.dirs.first { $0.name == "deps" }?.files.map(\.name) ?? [] }), here = Set(f.topNames())
        // A program counts only if cargo's list of its source files is there and all of them still exist.
        func program(_ n: String, in dir: String) -> Bool {
            let stem = n.replacingOccurrences(of: "-", with: "_") + "-"
            let lists = [f.path + "/" + dir + n + ".d"] + built.filter { $0.hasPrefix(stem) && $0.count == stem.count + 18 && $0.hasSuffix(".d") }.map { f.path + "/deps/" + $0 }
            return lists.contains { FS.isFile($0) }
        }
        for n in here where n.hasSuffix(".d") { if let gone = missingSource(f.path + "/" + n) { return n + " (its source " + gone + " is gone)" } }
        if let x = top(f, { n, isDir in
            if isDir { return dirs.contains(n) || n.hasSuffix(".dSYM") }
            if locks.contains(n) { return true }
            let e = ext(n)
            if ["d", "rlib", "rmeta", "a", "dylib", "so", "wasm"].contains(e) { return true }
            return e.isEmpty && program(n, in: "")
        }) { return x }
        for sub in f.tree.locked({ f.node.dirs }) {
            let g = Folder(tree: f.tree, node: sub, path: f.path + "/" + sub.name)
            var bad: String?
            switch sub.name {
            case "deps", "examples":
                bad = deep(g, skip: { $0.hasSuffix(".dSYM") }) { x, dir in
                    if ["o", "d", "rlib", "rmeta", "a", "dylib", "so", "wasm", "dwo", "dwp"].contains(ext(x.name)) { return true }
                    return ext(x.name).isEmpty && (matches(x.name, /.+-[0-9a-f]{16}/) || (sub.name == "examples" && dir == g.path && program(x.name, in: "examples/")))
                }
            case "build": bad = paths(g, /[^\/]+-[0-9a-f]{16}\/(?:output|stderr|root-output|invoked\.timestamp|build-script-[\w\-]+|build_script_\w+-[0-9a-f]{16}(?:\.d)?|out\/(?:[^\/]+\/)*[^\/]+\.(?:rs|o|a|h|hpp|c|cc|cpp|d|dylib|rlib|rmeta|ll|s|bc))/)
            case ".fingerprint": bad = paths(g, /[^\/]+-[0-9a-f]{16}\/(?:(?:lib|bin|test|example|bench|dep|doc|build|run)-[\w\-.]+|invoked\.timestamp|output-[\w\-]+)/)
            case "incremental": bad = paths(g, /[^\/]+-[0-9a-z]+\/(?:s-[\w\-]+\.lock|s-[\w\-]+\/[\w.\-]+\.(?:o|bin|rmeta))/)
            default: break
            }
            if let bad { return sub.name + "/" + bad }
        }
        return nil
    }

    /// First source file named in one of cargo's .d files that no longer exists.
    private static func missingSource(_ file: String) -> String? {
        for l in (FS.text(file) ?? "").split(whereSeparator: \.isNewline) {
            guard let c = l.range(of: ": ") else { continue }
            for p in l[c.upperBound...].replacingOccurrences(of: "\\ ", with: "\0").split(separator: " ") {
                let path = p.replacingOccurrences(of: "\0", with: " ")
                if path.hasPrefix("/"), !FS.exists(path) { return FS.tilde(path) }
            }
        }
        return nil
    }

    // MARK: Can it be built again?

    /// True if at least one file with one of these endings exists in the project, outside generated and hidden folders.
    static func hasSource(_ project: String, in subs: [String], exts: Set<String>) -> Bool {
        for s in subs {
            guard FS.isRealDir(project + "/" + s), let e = FileManager.default.enumerator(atPath: project + "/" + s) else { continue }
            var seen = 0
            while let p = e.nextObject() as? String, seen < 20_000 {
                seen += 1
                if exts.contains(ext(p)) { return true }
                if ["node_modules", "target", ".build", ".git"].contains(FS.name(p)) { e.skipDescendants() }
            }
        }
        return false
    }

    /// What is missing for cargo to build this package or workspace again, or nil.
    static func cargoProblem(_ dir: String, depth: Int = 0, seen: Set<String> = []) -> String? {
        if seen.contains(dir) { return nil }
        guard depth < 12, let raw = FS.text(dir + "/Cargo.toml") else { return "\(FS.name(dir))/Cargo.toml is missing" }
        let toml = raw.split(whereSeparator: \.isNewline).map { l in String(l.prefix { $0 != "#" }) }.joined(separator: "\n")
        for m in toml.matches(of: /path\s*=\s*["']([^"']+)["']/) {
            let p = String(m.output.1)
            let full = Scanner.canonical(p.hasPrefix("/") ? p : dir + "/" + p)
            if !FS.exists(full) { return "\(p) is missing" }
            if FS.isRealDir(full), full != dir, let gone = cargoProblem(full, depth: depth + 1, seen: seen.union([dir])) { return gone }
        }
        if let m = toml.firstMatch(of: /(?m)^\s*build\s*=\s*["']([^"']+)["']/), !FS.exists(dir + "/" + m.output.1) { return "\(m.output.1) is missing" }
        if toml.contains(/(?m)^\s*\[package\]/), !hasSource(dir, in: ["src"], exts: ["rs"]) {
            let named = toml.matches(of: /path\s*=\s*["']([^"']+\.rs)["']/)
            if named.isEmpty { return "the source code of “\(FS.name(dir))” is missing" }
        }
        if let m = toml.firstMatch(of: /(?ms)^\s*members\s*=\s*\[(.*?)\]/) {
            for q in m.output.1.matches(of: /["']([^"']+)["']/) {
                let pattern = String(q.output.1)
                if pattern.contains("*") {
                    guard pattern.hasSuffix("/*"), !pattern.dropLast(2).contains("*") else { return "the workspace members could not be read" }
                    let base = dir + "/" + pattern.dropLast(2)
                    let found = FS.list(base).filter { FS.isFile(base + "/" + $0 + "/Cargo.toml") }
                    if found.isEmpty { return "\(pattern) is empty" }
                    for n in found { if let p = cargoProblem(base + "/" + n, depth: depth + 1, seen: seen.union([dir])) { return p } }
                } else if pattern != ".", let p = cargoProblem(dir + "/" + pattern, depth: depth + 1, seen: seen.union([dir])) { return p }
            }
        }
        return nil
    }

    /// Where a locked package comes from, if a new download is not certain. Only public registries and GitHub count as certain.
    static func cargoSource(_ lock: String) -> String? {
        for m in lock.matches(of: /(?m)^source = "([^"]+)"/) {
            let u = String(m.output.1)
            if ["registry+https://github.com/rust-lang/crates.io-index", "sparse+https://index.crates.io/"].contains(u) || u.hasPrefix("git+https://github.com/") { continue }
            return String(u.prefix { $0 != "#" && $0 != "?" })
        }
        return nil
    }

    static func swiftProblem(_ dir: String) -> String? {
        guard let text = FS.text(dir + "/Package.swift") else { return "Package.swift is missing" }
        let live = text.split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        var subs = ["Sources", "Source", "src", "srcs"]
        for m in live.matches(of: /path:\s*"([^"]+)"/) {
            let p = String(m.output.1)
            if !FS.exists(p.hasPrefix("/") ? p : dir + "/" + p) { return "\(p) is missing" }
            if !p.hasPrefix("/"), !p.contains("..") { subs.append(p) }
        }
        return hasSource(dir, in: subs, exts: ["swift", "c", "m", "mm", "cpp"]) ? nil : "the source code is missing"
    }

    /// Downloaded source copies are git checkouts; any change in them is someone's work.
    static func editedCheckout(_ dir: String) -> String? {
        for n in FS.list(dir) where n != ".DS_Store" {
            let p = dir + "/" + n
            guard FS.exists(p + "/.git") else { return n }
            let st = Git.run(["status", "--porcelain", "-z", "--ignored"], in: p, timeout: 60)
            let own = Git.run(["rev-list", "--count", "HEAD", "--branches", "--not", "--remotes", "--tags"], in: p)
            if !st.ok || !st.out.isEmpty || own.out.trimmingCharacters(in: .whitespacesAndNewlines) != "0" { return n }
        }
        return nil
    }

    // MARK: Known caches in the home folder

    /// First file of a known cache that does not follow the tool's own naming, or nil.
    static func homeCache(_ rel: String, _ f: Folder) -> String? {
        switch rel {
        case ".npm/_cacache": return paths(f, /content-v2\/sha\d+\/[0-9a-f]{2}\/[0-9a-f]{2}\/[0-9a-f]+|index-v5\/[0-9a-f]{2}\/[0-9a-f]{2}\/[0-9a-f]+|tmp\/[0-9a-f]+/)
        case ".npm/_npx":
            return top(f) { n, d in d && matches(n, /[0-9a-f]{16}/) } ?? inEach(f) { g in
                if let x = top(g, { n, d in d ? n == "node_modules" : ["package.json", "package-lock.json"].contains(n) }) { return x }
                guard let n = g.tree.locked({ g.node.dirs.first }) else { return nil }
                let nm = Folder(tree: g.tree, node: n, path: g.path + "/node_modules")
                guard let have = npmRecord(nm.path + "/.package-lock.json") else { return "node_modules without npm’s record" }
                return npmStranger(nm, have: have, key: "node_modules") ?? nodeEdited(nm, record: nm.path + "/.package-lock.json") ?? nodeToolFile(nm)
            }
        case "Library/Caches/pip": return paths(f, /(?:http|http-v2)\/(?:[0-9a-f]\/)+[0-9a-f]+(?:\.body)?|selfcheck\/[0-9a-f]+|wheels\/(?:[0-9a-f]+\/)+(?:origin\.json|[\w.+\-]+\.whl)|CACHEDIR\.TAG/)
        case "Library/Caches/Homebrew":
            // Links in the top folder and in Cask lead to the files in downloads.
            let link = /(?:Cask\/)?[^\/]+--[^\/]+/
            let file = /downloads\/[0-9a-f]{64}--[^\/]+|portable-ruby-[\w.\-]+\.tar\.gz|\.cleaned|(?:all_commands_list|external_commands_list)\.txt|(?:linkage|descriptions|cask_descriptions)\.json|api\/(?:[^\/]+\/)*[^\/]+\.(?:json|txt|jws\.json\.payload|jws\.json\.payload\.index|etag|etag\.url|rb)|bootsnap\/[0-9a-f]+\/bootsnap\/(?:load-path-cache|gem-directories|compile-cache-\w+\/[0-9a-f]{2}\/[0-9a-f]+)|tool-selection\/\w+/
            return deep(f) { x, dir in matches(cut(dir + "/" + x.name, f), x.isSymlink ? link : file) }
        case "Library/Caches/pnpm": return paths(f, /lockfile-verified\.jsonl|metadata[\w\-]*-v[\d.]+\/[\w.\-]+\/(?:@[^\/]+\/)?[^\/]+\.json|v\d+\/metadata[\w\-]*\/[^\/]+\/(?:@[^\/]+\/)?[^\/]+\.jsonl/)
        case "Library/Caches/ms-playwright":
            return top(f) { n, d in d && matches(n, /(?:chromium|chromium_headless_shell|chromium_tip_of_tree|chromium_tip_of_tree_headless_shell|firefox|firefox_beta|webkit|ffmpeg)-\d+|\.links/) }
                ?? inEach(f) { g in g.name == ".links" ? paths(g, /[0-9a-f]{40}/) : after("INSTALLATION_COMPLETE", g) }
        case "Library/Caches/node-gyp": return top(f) { n, d in d && matches(n, /\d+\.\d+\.\d+[\w.\-]*/) } ?? inEach(f) { after("installVersion", $0) }
        case ".cargo/registry/cache": return paths(f, /index\.crates\.io-[0-9a-f]{16}\/[^\/]+\.crate/)
        case ".cargo/registry/src": return top(f) { n, d in d && matches(n, /index\.crates\.io-[0-9a-f]{16}/) } ?? inEach(f) { r in top(r) { _, d in d } ?? inEach(r) { after(".cargo-ok", $0) } }
        case "Library/Caches/Google/Chrome":
            return paths(f, /(?:Default|Profile \d+|Guest Profile|System Profile)\/(?:Storage\/ext\/\w+\/\w+\/)?(?:Cache|Code Cache)\/(?:\w+\/)?(?:index|index-dir\/(?:the-real-index|temp-index)|[0-9a-f]{16}_[0-9s]|data_\d|f_[0-9a-f]{6}|No_Vary_Search\/(?:journal\.baj|snapshot\.baf)|journal\.baj|snapshot\.baf)/)
        default: return "contents that diskSpacer has no list for"
        }
    }

    /// Xcode's shared caches of compiled system modules.
    static func xcodeShared(_ f: Folder) -> String? {
        let ok: Set<String> = f.name == "SymbolCache.noindex" ? ["plist"] : ["pcm", "timestamp", "swiftmodule", "modulevalidation", "sdkstatcache"]
        return deep(f) { x, _ in ok.contains(ext(x.name)) }
    }

    /// Runs a check in every direct subfolder.
    private static func inEach(_ f: Folder, _ check: (Folder) -> String?) -> String? {
        for d in f.tree.locked({ f.node.dirs }) {
            if let x = check(Folder(tree: f.tree, node: d, path: f.path + "/" + d.name)) { return d.name + "/" + x }
        }
        return nil
    }

    // MARK: npm

    static func npmRecord(_ path: String) -> [String: Any]? {
        guard let t = FS.text(path), let j = try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any] else { return nil }
        return j["packages"] as? [String: Any]
    }
    /// Hidden entries that npm, pnpm and common build tools keep at the top of node_modules.
    static let nodeHidden: Set<String> = [".bin", ".package-lock.json", ".modules.yaml", ".pnpm", ".pnpm-workspace-state.json", ".pnpm-workspace-state-v1.json", ".yarn-integrity", ".cache", ".vite", ".vite-temp", ".prisma", ".DS_Store"]

    /// First entry of a node_modules folder that npm has no record of installing.
    static func npmStranger(_ f: Folder, have: [String: Any], key: String) -> String? {
        f.tree.locked {
            var stack = [(f.node, key)]
            while let (dir, key) = stack.popLast() {
                let hidden: (String) -> Bool = { $0.hasPrefix(".") && nodeHidden.contains($0) }
                if let x = dir.files.first(where: { !hidden($0.name) && have[key + "/" + $0.name] == nil }) { return x.name }
                for d in dir.dirs where !hidden(d.name) {
                    let scoped = d.name.hasPrefix("@")
                    if scoped, let x = d.files.first(where: { $0.name != ".DS_Store" && have[key + "/" + d.name + "/" + $0.name] == nil }) { return d.name + "/" + x.name }
                    for (p, k) in scoped ? d.dirs.map({ ($0, key + "/" + d.name + "/" + $0.name) }) : [(d, key + "/" + d.name)] {
                        if have[k] == nil { return String(k.dropFirst(key.count + 1)) }
                        if let inner = p.dirs.first(where: { $0.name == "node_modules" }) { stack.append((inner, k + "/node_modules")) }
                    }
                }
            }
            return nil
        }
    }

    private static let toolFolders: [String: Set<String>] = [
        ".cache": ["js", "mjs", "cjs", "map", "json"], ".vite": ["js", "mjs", "cjs", "map", "json", "css"], ".vite-temp": ["js", "mjs", "cjs", "map", "json"],
        ".prisma": ["js", "mjs", "cjs", "ts", "json", "wasm", "node", "prisma"]]

    /// First file in a build tool's own folder at the top of node_modules that is not of a kind the tool writes.
    static func nodeToolFile(_ f: Folder) -> String? {
        for d in f.tree.locked({ f.node.dirs }) {
            guard let ok = toolFolders[d.name] else { continue }
            let g = Folder(tree: f.tree, node: d, path: f.path + "/" + d.name)
            if let x = deep(g, { x, _ in ok.contains(ext(x.name)) || matches(x.name, /[0-9a-f]{16,}/) }) { return d.name + "/" + x }
        }
        return nil
    }

    /// First file touched after the install.
    /// - Each file is compared with the time the package manager wrote its record.
    /// - Files of one package are written one after the other. A pause of more than a minute means that something was
    ///   edited, added or moved in by hand, even if a later install has moved the record's time forward.
    ///   Compiled add-ons (.node) are left out of that: they are often built or packed at another time.
    static func nodeEdited(_ f: Folder, record: String) -> String? {
        guard let r = FS.info(record) else { return "files without an install record" }
        let written = Int32(clamping: r.st_mtimespec.tv_sec) &+ 5, end = max(written, Int32(clamping: r.st_ctimespec.tv_sec) &+ 5)
        var hit: String?
        // A package starts at each folder directly below a node_modules folder (or below an @scope in one).
        func package(_ d: DirNode, _ p: String) {
            var all: [(FileEntry, String)] = [], stack = [(d, p)], inner: [(DirNode, String)] = []
            f.tree.locked { while let (n, q) = stack.popLast() {
                for x in n.files where !x.isSymlink && x.name != ".DS_Store" { all.append((x, q + "/" + x.name)) }
                for c in n.dirs { if c.name == "node_modules", n === d { inner.append((c, q + "/" + c.name)) } else { stack.append((c, q + "/" + c.name)) } }
            } }
            if let x = all.first(where: { x, _ in x.mtime > written || x.created > written || x.changed > end }) { hit = cut(x.1, f); return }
            let plain = all.filter { !$0.0.name.hasSuffix(".node") }
            for time in [\FileEntry.mtime, \.created] {
                let sorted = plain.sorted { $0.0[keyPath: time] < $1.0[keyPath: time] }
                guard let i = sorted.indices.dropFirst().first(where: { sorted[$0].0[keyPath: time] > sorted[$0 - 1].0[keyPath: time] &+ 60 }) else { continue }
                hit = cut(sorted[i * 2 > sorted.count ? i : i - 1].1, f); return // name one from the smaller side
            }
            for (n, q) in inner { modules(n, q) }
        }
        func modules(_ m: DirNode, _ p: String) {
            if let x = f.tree.locked({ m.files }).first(where: { !$0.isSymlink && !nodeHidden.contains($0.name) && ($0.mtime > written || $0.changed > end) }) { hit = cut(p + "/" + x.name, f); return }
            for d in f.tree.locked({ m.dirs }) where hit == nil && toolFolders[d.name] == nil {
                let q = p + "/" + d.name
                if d.name == ".bin" { if let x = f.tree.locked({ d.files }).first(where: { !$0.isSymlink && ($0.changed > end || $0.mtime > written) }) { hit = cut(q + "/" + x.name, f) } }
                else if d.name == ".pnpm" { for s in f.tree.locked({ d.dirs }) where hit == nil { if let n = s.name == "node_modules" ? s : f.tree.locked({ s.dirs.first { $0.name == "node_modules" } }) { modules(n, q + "/" + s.name + (n === s ? "" : "/node_modules")) } } }
                else if d.name.hasPrefix("@") { for c in f.tree.locked({ d.dirs }) where hit == nil { package(c, q + "/" + c.name) } }
                else { package(d, q) }
            }
        }
        modules(f.node, f.path)
        return hit
    }
}
