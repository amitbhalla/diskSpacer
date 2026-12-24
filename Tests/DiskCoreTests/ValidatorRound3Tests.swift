import XCTest
@testable import DiskCore

/// Round 3: attacks on the install-time comparison, address checks, the scanner's change time and trimming while git is used.
extension ValidatorTests {
    /// node() with a package of `n` original files installed two hours ago, and a record rewritten a minute ago by a second "npm install".
    private func reinstalled(_ originals: Int, _ change: (String) throws -> Void) throws -> String {
        let nm = try node()
        for i in 2..<max(originals, 2) { try put("web/node_modules/left/o\(i).js", "orig", age: 7200) }
        Originals.shared.remember("sha512-x", snapshot(nm + "/left"))
        for d in ["/left", ""] { try stamp(nm + d, 7200) }
        try change(nm); try stamp(nm + "/.package-lock.json", 60); return nm
    }
    func testR3NodeMinorityEdit() throws {
        notSafe(try reinstalled(5) { nm in try self.put("web/node_modules/left/o2.js", "fix"); try self.stamp(nm + "/left/o2.js", 3600) }, "1 of 5 files edited, then a second install")
    }
    func testR3NodeMajorityEdit() throws {
        notSafe(try reinstalled(3) { nm in for f in ["index.js", "o2.js"] { try self.put("web/node_modules/left/" + f, "fix"); try self.stamp(nm + "/left/" + f, 3600) } }, "2 of 3 files edited by hand, then a second install")
    }
    func testR3NodeOwnFolderInPackage() throws {
        notSafe(try reinstalled(3) { nm in for i in 0..<10 { try self.put("web/node_modules/left/photos/wedding\(i).jpg", "mine"); try self.stamp(nm + "/left/photos/wedding\(i).jpg", 3600) } }, "10 own photos put in a 3-file package, then a second install")
    }
    func testR3NodeOldOwnFolderInPackage() throws {
        notSafe(try reinstalled(3) { nm in for i in 0..<10 { try self.put("web/node_modules/left/photos/wedding\(i).jpg", "mine", age: 9_000_000) } }, "10 own old photos moved into a 3-file package, then a second install")
    }
    func testR3WorkspaceChildWithRecord() throws {
        let e = #""packages/a/node_modules/left":{"version":"1.0.0","resolved":"https://registry.npmjs.org/left/-/left-1.0.0.tgz","integrity":"sha512-w"}"#
        try put("mono/package.json", #"{"name":"mono","workspaces":["packages/*"]}"#); try put("mono/package-lock.json", "{\"packages\":{\"\":{\"name\":\"mono\"},\"packages/a\":{\"name\":\"a\",\"dependencies\":{\"left\":\"1.0.0\"}},\(e)}}")
        try put("mono/packages/a/package.json", #"{"name":"a","dependencies":{"left":"1.0.0"}}"#); try put("mono/packages/a/node_modules/left/package.json", "{}", age: 7200)
        try put("mono/packages/a/node_modules/left/index.js", "x", size: 9000, age: 7200); try put("mono/node_modules/.package-lock.json", "{\"packages\":{\(e)}}")
        let nm = box + "/mono/packages/a/node_modules"; Originals.shared.remember("sha512-w", snapshot(nm + "/left")); isSafe(nm)
        try put("mono/packages/a/node_modules/mylib/index.js", "mine", age: 7200); notSafe(nm, "stranger in a workspace child"); try FileManager.default.removeItem(atPath: nm + "/mylib")
        try put("mono/packages/a/package.json", #"{"name":"a","dependencies":{"left":"2.0.0"}}"#); notSafe(nm, "workspace child package.json out of step with the lockfile; npm ci stops")
    }
    func testR3NpxStranger() throws {
        let d = "home/.npm/_npx/0123456789abcdef", e = #"{"packages":{"node_modules/left":{"version":"1.0.0","integrity":"sha512-n"}}}"#
        try put(d + "/package.json", "{}"); try put(d + "/node_modules/left/index.js", size: 9000, age: 7200); try put(d + "/node_modules/.package-lock.json", e); Originals.shared.remember("sha512-n", snapshot(box + "/" + d + "/node_modules/left")); isSafe(home + "/.npm/_npx")
        try put(d + "/node_modules/mine/a.js", "mine"); notSafe(home + "/.npm/_npx", "own package in _npx")
    }
    // MARK: Python
    func testR3VenvLocalVersion() throws {
        let v = try venv("six==1.16.0+corp1\n"); try put("py/.venv/lib/python3.12/site-packages/six-1.16.0.dist-info/METADATA", "Name: six\nVersion: 1.16.0+corp1\n", age: 7200); notSafe(v, "version with a +local part; PyPI never accepts those")
    }
    func testR3VenvPrivateAddress() throws {
        let u = "https://files.corp.invalid/six-1.16.0.whl", v = try venv("six @ \(u)\n"), i = "py/.venv/lib/python3.12/site-packages/six-1.16.0.dist-info"
        try put(i + "/direct_url.json", "{\"url\":\"\(u)\",\"archive_info\":{}}"); try put(i + "/RECORD", "six.py,,\nsix-1.16.0.dist-info/METADATA,,\nsix-1.16.0.dist-info/RECORD,,\nsix-1.16.0.dist-info/direct_url.json,,\n")
        try stamp(box + "/" + i, 7200); notSafe(v, "package pinned to a private web address")
    }
    func testR3VenvIndexInNestedFile() throws {
        let v = try venv("-r deps/base.txt\n"); try put("py/deps/base.txt", "--index-url https://pypi.corp.invalid/simple\nsix==1.16.0\n"); notSafe(v, "private index named in a nested requirements file")
    }
    func testR3VenvPackageWithoutMetadata() throws {
        let v = try venv(), i = "py/.venv/lib/python3.12/site-packages/lost-1.0.dist-info"; try put("py/.venv/lib/python3.12/site-packages/lost.py", "x", age: 7200)
        try put(i + "/RECORD", "lost.py,,\nlost-1.0.dist-info/RECORD,,\n"); notSafe(v, "installed package without METADATA is pinned nowhere")
    }
    // MARK: cargo
    func testR3CargoMissingBuildScript() throws { let t = try cargo(); try put("rs/Cargo.toml", "[package]\nname='x'\nbuild = \"gen.rs\""); notSafe(t, "Cargo.toml names a build script that is gone") }
    func testR3CargoPrivateRegistryCache() throws {
        try put("home/.cargo/registry/cache/cargo.corp.invalid-0123456789abcdef/secret-1.0.0.crate", size: 9000); notSafe(home + "/.cargo/registry/cache", "crates from a private registry")
    }
    // MARK: scanner
    func testR3ChangeTimeMatchesLstat() throws {
        let a = try put("st/a", size: 9000, age: 5000); try FileManager.default.copyItem(atPath: a, toPath: box + "/st/clone"); link(a, box + "/st/hard"); symlink(a, box + "/st/sym"); try put("st/ü empty", "")
        for root in [box + "/st", FS.home + "/Downloads/agent/diskSpacer"] {
            let s = Scanner(path: root), d = DispatchSemaphore(value: 0); s.onFinish = { _ in d.signal() }; s.start(); d.wait(); var n = 0, bad = 0
            var stack = [(s.tree.root, s.tree.rootPath)]
            while let (x, p) = stack.popLast() {
                for f in x.files { guard let i = FS.info(p + "/" + f.name) else { continue }; n += 1; if Int(f.changed) != i.st_ctimespec.tv_sec || Int(f.created) != i.st_birthtimespec.tv_sec || Int(f.mtime) != i.st_mtimespec.tv_sec { bad += 1 } }
                for c in x.dirs { stack.append((c, p + "/" + c.name)) }
            }
            print("CTIME \(n) files compared, \(bad) differ"); XCTAssertLessThanOrEqual(bad, root.hasPrefix(box) ? 0 : 5)
        }
    }
    // MARK: trimming while someone commits
    func testR3CommitsDuringTrimSurvive() throws {
        for round in 0..<6 {
            let (w, bare) = try repo(); var made: [String] = [], stop = false; let l = NSLock(), g = DispatchGroup()
            DispatchQueue.global().async(group: g) {
                usleep(UInt32(round) * 60_000)
                while !l.withLock({ stop }) {
                    if Git.run(["commit", "-q", "--allow-empty", "-m", "during"], in: w).ok { let c = Git.run(["rev-parse", "HEAD"], in: w).out.trimmingCharacters(in: .whitespacesAndNewlines); l.withLock { made.append(c) } }
                    usleep(150_000)
                }
            }
            let r = try? remover.trimGit(w, bytes: 0); l.withLock { stop = true }; g.wait()
            for c in made where !c.isEmpty {
                let here = Git.run(["cat-file", "-e", c], in: w).ok, there = r.map { Git.run(["--git-dir=" + $0.trashed, "cat-file", "-e", c], in: w).ok } ?? false
                XCTAssertTrue(here || there, "commit \(c) lost in round \(round)")
            }
            print("TRIMRACE round \(round): trimmed \(r != nil), commits \(made.count)")
            if let r { try remover.free(r) }
            try FileManager.default.removeItem(atPath: w); try FileManager.default.removeItem(atPath: bare)
        }
    }
    /// Read-only: which node_modules folders keep the tree locked longest while nodeEdited runs?
    func testR3NodeEditedLockHold() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["VALIDATOR_HOME"] == nil)
        let s = Scanner(path: FS.home + "/Downloads"), d = DispatchSemaphore(value: 0); s.onFinish = { _ in d.signal() }; s.start(); d.wait()
        var out: [(Double, String)] = [], stack = [(s.tree.root, s.tree.rootPath)]
        while let (n, p) = stack.popLast() {
            for c in n.dirs {
                let q = p + "/" + c.name; if c.name != "node_modules" { stack.append((c, q)); continue }
                guard let r = [".package-lock.json", ".modules.yaml", ".yarn-integrity"].map({ q + "/" + $0 }).first(where: FS.isFile) else { continue }
                let a = Date(); _ = Contents.nodeEdited(Rules.Folder(tree: s.tree, node: c, path: q), record: r); out.append((Date().timeIntervalSince(a), q))
            }
        }
        for (t, q) in out.sorted(by: { $0.0 > $1.0 }).prefix(5) { print(String(format: "NODEEDITED %.3f s ", t) + q) }
    }
    /// Read-only: how long does each home cache check keep other threads from reading the tree?
    func testR3HomeCacheLockHold() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["VALIDATOR_HOME"] == nil)
        for rel in [".npm/_cacache", ".npm/_npx", "Library/Caches/pip", "Library/Caches/Homebrew", "Library/Caches/pnpm", "Library/Caches/node-gyp", "Library/Caches/ms-playwright", ".cargo/registry/src", "Library/Caches/Google/Chrome"] where FS.isRealDir(FS.home + "/" + rel) {
            let s = Scanner(path: FS.home + "/" + rel), d = DispatchSemaphore(value: 0); s.onFinish = { _ in d.signal() }; s.start(); d.wait()
            let done = DispatchSemaphore(value: 0), t0 = Date(); nonisolated(unsafe) var hit: String?
            DispatchQueue.global().async { hit = Contents.homeCache(rel, Rules.Folder(tree: s.tree, node: s.tree.root, path: s.tree.rootPath)); done.signal() }
            var worst = 0.0; while done.wait(timeout: .now() + 0.002) == .timedOut { let a = Date(); s.tree.locked {}; worst = max(worst, Date().timeIntervalSince(a)) }
            print(String(format: "HOMECACHE %@ took %.3f s, longest wait %.3f s, finding: %@", rel, Date().timeIntervalSince(t0), worst, hit ?? "none"))
        }
    }
    // MARK: round 4
    func testR4NodeWholePackageReplaced() throws {
        notSafe(try reinstalled(3) { nm in for f in ["package.json", "index.js", "o2.js"] { try self.put("web/node_modules/left/" + f, "my fork"); try self.stamp(nm + "/left/" + f, 3600) } }, "whole package replaced by an own fork, then a second install")
    }
    func testR4NodeCleanSecondInstallStaysSafe() throws { isSafe(try reinstalled(5) { _ in }) }
    func testR4VenvPublicPinsStaySafe() throws {
        isSafe(try venv("-r deps/base.txt\n-c deps/limits.txt\n").isEmpty ? "" : { try put("py/deps/base.txt", "six==1.16.0\n"); try put("py/deps/limits.txt", "six<2\n"); return box + "/py/.venv" }())
        try put("py/deps/limits.txt", "--extra-index-url https://pypi.corp.invalid/simple\n"); notSafe(box + "/py/.venv", "private index in a constraints file")
    }
    func testR4VenvIncludeLoopEnds() throws { let v = try venv("-r requirements-b.txt\nsix==1.16.0\n"); try put("py/requirements-b.txt", "-r requirements.txt\n"); _ = rules().recheck(v) }
}
