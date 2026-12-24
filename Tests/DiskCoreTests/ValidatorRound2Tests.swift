import XCTest
@testable import DiskCore

/// Round 2: attacks on the allowlists, version parsing, source checks, journal, git comparison and batching.
extension ValidatorTests {
    // MARK: swift allowlist
    func swiftPkg(_ d: String = "s2") throws -> String {
        try put(d + "/Package.swift", "// x"); try put(d + "/Sources/a/a.swift"); try put(d + "/.build/workspace-state.json"); try put(d + "/.build/debug.yaml"); try put(d + "/.build/debug/a.build/a.o", size: 9000)
        return box + "/" + d + "/.build"
    }
    func testR2SwiftGeneralFilesDirectlyInDebug() throws {
        let b = try swiftPkg()
        for f in ["debug/research-notes.txt", "debug/results.json", "debug/MyOnlyDraft.swift", "debug/history.db", "debug/drawing.png", "debug/thesis/chapter1.txt", "debug/notes", "release/a/passwords.yaml"] {
            try put("s2/.build/" + f, "mine"); notSafe(b, "own file .build/\(f)"); try FileManager.default.removeItem(atPath: b + "/" + f)
        }
    }
    func testR2SwiftPackagedApp() throws {
        let b = try swiftPkg(); try put("s2/.build/release/MyApp.app/Contents/MacOS/MyApp", size: 9000)
        notSafe(b, "a packaged .app in .build; swift build never makes one, so the command does not bring it back")
        try FileManager.default.removeItem(atPath: b + "/release"); try put("s2/.build/debug/My.bundle/thesis.docx", "mine"); notSafe(b, "own document inside a bundle")
    }
    func testR2SwiftOnlyTestsLeft() throws {
        let b = try swiftPkg(); try put("s2/Tests/t/t.swift"); try FileManager.default.removeItem(atPath: box + "/s2/Sources"); notSafe(b, "Sources is gone, only Tests is left")
    }

    // MARK: cargo
    func testR2CargoMemberMissingIsNotSafe() throws {
        let t = try cargo()
        try put("rs/Cargo.toml", "[workspace]\ndefault-members = [\"a\"]\nmembers = [\"a\", \"b\"]\n"); try put("rs/a/Cargo.toml", "[package]\nname='a'"); try put("rs/a/src/lib.rs")
        notSafe(t, "workspace member b is gone; the first match was default-members")
    }
    func testR2CargoPathDependencyWithoutSource() throws {
        let t = try cargo(); try put("rs/Cargo.toml", "[package]\nname='x'\n[dependencies]\ny = { path = \"../y\" }"); try put("y/README", "empty")
        notSafe(t, "path dependency folder exists but holds no crate")
    }
    func testR2CargoProgramWhoseSourceIsGone() throws {
        let t = try cargo(); try put("rs/target/release/oldtool", size: 9000); try put("rs/target/release/oldtool.d", "\(t)/release/oldtool: \(box)/rs/src/bin/oldtool.rs")
        notSafe(t, "release/oldtool was built from src/bin/oldtool.rs, which is gone; its .d file says so")
    }
    func testR2CargoUncheckedPlaces() throws {
        let t = try cargo()
        for f in ["release/build/x-0123456789abcdef/out/thesis.docx", "release/examples/notes", "release/.fingerprint/x-0123456789abcdef/thesis.docx", "release/incremental/x-1abc/thesis.docx"] {
            try put("rs/target/" + f, "mine"); notSafe(t, "own file target/\(f)"); try FileManager.default.removeItem(atPath: t + "/" + f)
        }
    }
    func testR2CargoPrivateRegistry() throws {
        let t = try cargo(); try put("rs/Cargo.lock", "version = 4\n[[package]]\nname = \"p\"\nversion = \"1.0.0\"\nsource = \"git+file:///gone/p#0123456789012345678901234567890123456789\"\n")
        notSafe(t, "Cargo.lock needs a git repository on this disk that is gone")
    }

    // MARK: node
    func stampTree(_ d: String, _ age: TimeInterval) throws { for p in try FileManager.default.subpathsOfDirectory(atPath: d) + [""] { try stamp(p.isEmpty ? d : d + "/" + p, age) } }
    func testR2NodeEditSoonAfterInstallThenSecondInstall() throws {
        let nm = try node(); try stampTree(nm, 7200); isSafe(nm)
        try "my fix".write(toFile: nm + "/left/index.js", atomically: false, encoding: .utf8); try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-7200 + 300)], ofItemAtPath: nm + "/left/index.js")
        notSafe(nm, "edited 5 minutes after the install")
        try stamp(nm + "/.package-lock.json", 60) // what any later "npm install" does
        notSafe(nm, "edited 5 minutes after the install, then npm install ran again")
    }
    func testR2NodeToolFoldersUnchecked() throws {
        let nm = try node()
        for f in [".cache/mine/thesis.docx", ".vite/backup.sqlite", ".prisma/notes.txt", ".vite-temp/wedding.jpg"] {
            try put("web/node_modules/" + f, "mine"); notSafe(nm, "own file node_modules/\(f)"); try FileManager.default.removeItem(atPath: nm + "/" + f)
        }
    }
    func testR2NodeLocalGitDependencyGone() throws {
        let nm = try node(), e = #""node_modules/left":{"version":"1.0.0","resolved":"git+file:///gone/left#0123456789012345678901234567890123456789"}"#
        try put("web/package-lock.json", "{\"lockfileVersion\":3,\"packages\":{\"\":{\"name\":\"web\"},\(e)}}"); notSafe(nm, "installed from a git repository on this disk that is gone")
    }
    func testR2NodeLockOutOfStepWithPackageJson() throws {
        let nm = try node(); try put("web/package.json", #"{"name":"web","dependencies":{"left":"^2.0.0","right":"1.0.0"}}"#)
        try put("web/package-lock.json", #"{"lockfileVersion":3,"packages":{"":{"name":"web","dependencies":{"left":"1.0.0"}},"node_modules/left":{"version":"1.0.0","resolved":"https://registry.npmjs.org/left/-/left-1.0.0.tgz"}}}"#)
        notSafe(nm, "package.json asks for other packages than the lockfile, so the shown command npm ci stops with an error")
    }
    func testR2PnpmLocalTarballGone() throws {
        try put("pn/package.json", "{}"); let l = "lockfileVersion: '9.0'\n\npackages:\n\n  left@file:../gone/left.tgz:\n    resolution: {integrity: sha512-x, tarball: file:../gone/left.tgz}\n"
        try put("pn/pnpm-lock.yaml", l); try put("pn/node_modules/.pnpm/lock.yaml", l); try put("pn/node_modules/.pnpm/left@1.0.0/node_modules/left/index.js", size: 5000); try put("pn/node_modules/.modules.yaml", "x")
        notSafe(box + "/pn/node_modules", "pnpm package comes from a local tarball that is gone")
    }
    func testR2FileMovedInWithOldDates() throws {
        let nm = try node(); try stampTree(nm, 7200); let p = try put("photo.jpg", "wedding", age: 9_000_000); sleep(7); XCTAssertEqual(rename(p, nm + "/left/photo.jpg"), 0)
        let i = FS.info(nm + "/left/photo.jpg")!, m = FS.info(nm + "/.package-lock.json")!; print("KNOWNGAP change time minus install: \(i.st_ctimespec.tv_sec - m.st_mtimespec.tv_sec) s")
        notSafe(nm, "documented gap: file moved in with old dates")
    }

    // MARK: venv
    func testR2VenvMarkerExcludesTheLine() throws { let v = try venv("six==1.16.0 ; python_version < \"3\"\n"); notSafe(v, "the pin applies only to Python 2, so the command would not install six") }
    func testR2VenvUvLockLocalSource() throws {
        let v = try venv("# none\n"); try put("py/uv.lock", "version = 1\n\n[[package]]\nname = \"six\"\nversion = \"1.16.0\"\nsource = { registry = \"/gone/wheels\" }\n"); notSafe(v, "uv.lock takes six from a local folder that is gone")
    }
    func testR2VenvTouchedDistInfoHidesSameSizeEdit() throws {
        let v = try venv(), sp = v + "/lib/python3.12/site-packages"
        try put("py/.venv/lib/python3.12/site-packages/six-1.16.0.dist-info/RECORD", "six.py,sha256=AAAA,4\nsix-1.16.0.dist-info/METADATA,,\nsix-1.16.0.dist-info/RECORD,,\n"); try stamp(sp + "/six-1.16.0.dist-info", 7200)
        try "ORIG".write(toFile: sp + "/six.py", atomically: false, encoding: .utf8); try stamp(sp + "/six.py", 3600); notSafe(v, "same-size edit")
        try stamp(sp + "/six-1.16.0.dist-info", 60); notSafe(v, "same-size edit, then the dist-info folder was touched (Finder does that)")
    }

    // MARK: next, home caches
    func testR2NextUncheckedKinds() throws {
        try put("n2/package.json", #"{"dependencies":{"next":"15"}}"#); try put("n2/app/page.tsx"); try put("n2/.next/BUILD_ID"); try put("n2/.next/server/app.js", size: 9000); let n = box + "/n2/.next"
        for f in ["static/wedding.jpg", "static/thesis.docx", "server/research.html", "cache/backup.tar.gz", "cache/data.db", "server/my-script.py"] { try put("n2/.next/" + f, "mine"); notSafe(n, "own file .next/\(f)"); try FileManager.default.removeItem(atPath: n + "/" + f) }
    }
    func testR2HomeCachesDeeper() throws {
        for (d, base, f) in [("Library/Caches/ms-playwright", "chromium-1/INSTALLATION_COMPLETE", "chromium-1/thesis.docx"), (".npm/_cacache", "content-v2/sha512/ab/cd/ef01", "content-v2/backup.tar.gz"),
                             ("Library/Caches/Homebrew", "downloads/\(String(repeating: "a", count: 64))--x.tar.gz", "Cask/thesis.docx"), ("Library/Caches/pnpm", "metadata-v1.3/registry.npmjs.org/a.json", "metadata-v1.3/novel.epub")] {
            try put("home/\(d)/\(base)", size: 9000); isSafe(home + "/" + d); if d.hasSuffix("playwright") { sleep(7) }; try put("home/\(d)/\(f)", "mine"); notSafe(home + "/" + d, "own file ~/\(d)/\(f)")
        }
    }

    // MARK: git
    func testR2TrimPutBackRoundTrip() throws {
        let (w, _) = try repo(); try put("work/f.txt", "dirty"); let st = git(["status", "--porcelain"], w).out, all = git(["rev-list", "--all"], w).out
        let r = try remover.trimGit(w, bytes: 0); XCTAssertEqual(git(["status", "--porcelain"], w).out, st)
        try remover.putBack(r); XCTAssertEqual(git(["rev-list", "--all"], w).out, all); XCTAssertEqual(git(["status", "--porcelain"], w).out, st)
        XCTAssertEqual(FS.list(w).filter { $0.contains("diskspacer") }, []); XCTAssertTrue(remover.history.contains { $0.label.hasPrefix("Short git") && $0.state == .inTrash })
    }
    func testR2PutBackRefusesEveryKindOfNewWork() throws {
        let steps: [(String, (String) throws -> Void)] = [
            ("tag", { self.git(["tag", "mine"], $0) }), ("note", { self.git(["notes", "add", "-m", "n"], $0) }), ("staged", { try self.put("work/s", "s"); self.git(["add", "s"], $0) }),
            ("amended then reset", { try self.put("work/f.txt", "z"); self.git(["commit", "-qam", "z"], $0); self.git(["reset", "-q", "--hard", "HEAD@{1}"], $0) }), ("detached commit", { self.git(["checkout", "-q", "--detach"], $0); self.git(["commit", "-q", "--allow-empty", "-m", "d"], $0); self.git(["checkout", "-q", "main"], $0) })]
        for (n, step) in steps {
            let (w, bare) = try repo(), r = try remover.trimGit(w, bytes: 0); try step(w)
            XCTAssertThrowsError(try remover.putBack(r), "new work not noticed: \(n)"); try remover.free(r)
            try FileManager.default.removeItem(atPath: w); try FileManager.default.removeItem(atPath: bare)
        }
    }
    func testR2TrimAfterServerWasRewound() throws {
        let (w, bare) = try repo(); git(["update-ref", "refs/heads/main", git(["rev-parse", "main~1"], bare).out.trimmingCharacters(in: .newlines)], bare)
        XCTAssertThrowsError(try remover.trimGit(w, bytes: 0), "the server lost the last commit")
    }

    // MARK: tree while it changes, long lock holds
    func testR2QueriesWhileTreeChanges() throws {
        for i in 0..<400 { try put("busy/d\(i % 40)/e\(i)/f\(i).bin", size: 5000) }
        for _ in 0..<15 {
            let sc = Scanner(path: box + "/busy"), t = sc.tree, d = DispatchSemaphore(value: 0); sc.onFinish = { _ in d.signal() }; sc.start()
            let g = DispatchGroup()
            for k in 0..<4 { DispatchQueue.global().async(group: g) { for i in 0..<60 { _ = t.search("f\(i)", limit: 50); _ = t.reclaimable(paths: [t.rootPath]); _ = t.largestFiles(limit: 9, minimum: 1) { _ in true }; if k == 0 { t.remove(path: t.rootPath + "/d\(i % 40)/e\(i)") } } } }
            g.wait(); d.wait(); XCTAssertGreaterThanOrEqual(t.root.alloc, 0)
        }
    }
    /// The whole pipeline on the real home folder, read-only: how long can the window wait for the lock while rules run?
    func testR2LockHoldDuringAnalysis() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["VALIDATOR_HOME"] == nil)
        let s = ScanSession(path: FS.home), d = DispatchSemaphore(value: 0); s.onDone = { d.signal() }; s.start(); var waits: [Double] = []
        while d.wait(timeout: .now() + 0.002) == .timedOut { let a = Date(); s.tree.locked {}; waits.append(Date().timeIntervalSince(a)) }
        waits.sort(by: >); print("LOCK during analysis: longest \(waits.prefix(5).map { String(format: "%.3f", $0) })")
    }
}
