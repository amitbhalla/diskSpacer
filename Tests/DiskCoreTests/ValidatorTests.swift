import XCTest
@testable import DiskCore

/// Independent validator's adversarial cases. Each test states what must hold; a failure is a finding.
/// Works only in throwaway folders; items it puts in the Trash are erased again by the same test.
final class ValidatorTests: XCTestCase {
    var box = "", support = "", home = ""
    var remover: Remover!

    override func setUpWithError() throws {
        box = Scanner.canonical(NSTemporaryDirectory()) + "/dsval-" + UUID().uuidString
        support = box + "-support"; home = box + "/home"
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        remover = Remover(support: URL(fileURLWithPath: support))
        setenv("DISKSPACER_TEST", "1", 1)
    }
    override func tearDownWithError() throws {
        for r in remover.history where r.state == .inTrash { try? remover.free(r) }
        try? FileManager.default.removeItem(atPath: box); try? FileManager.default.removeItem(atPath: support)
    }

    // MARK: helpers
    @discardableResult func put(_ rel: String, _ text: String = "x", size: Int = 0, age: TimeInterval = 0) throws -> String {
        let p = box + "/" + rel
        try FileManager.default.createDirectory(atPath: FS.parent(p), withIntermediateDirectories: true)
        try (size > 0 ? Data(count: size) : Data(text.utf8)).write(to: URL(fileURLWithPath: p))
        if age != 0 { try stamp(p, age) }
        return p
    }
    func stamp(_ p: String, _ age: TimeInterval) throws {
        let d = Date().addingTimeInterval(-age)
        try FileManager.default.setAttributes([.modificationDate: d, .creationDate: d], ofItemAtPath: p)
    }
    func rules() -> Rules { Rules(home: home, inUse: InUse(uses: [], reliable: true), refs: References(home: home)) }
    func notSafe(_ p: String, _ why: String, line: UInt = #line) {
        let s = rules().recheck(p)
        print("WHY \(why) => \(s.map { $0.cautions.joined(separator: " | ") } ?? "not suggested")")
        XCTAssertNotEqual(s?.tier, .safe, "FALSE SAFE: \(why)\n   passes: \(s?.checks.map(\.text) ?? [])", line: line)
    }
    func isSafe(_ p: String, line: UInt = #line) { let s = rules().recheck(p); XCTAssertEqual(s?.tier, .safe, "fixture should start safe: \(s?.cautions ?? ["no suggestion"])", line: line) }
    @discardableResult func git(_ a: [String], _ dir: String) -> Shell.Output {
        let r = Git.run(["-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"] + a, in: dir)
        XCTAssertTrue(r.ok, "git \(a): \(r.err)"); return r
    }

    // MARK: node
    func node(_ d: String = "web") throws -> String {
        let e = #""node_modules/left":{"version":"1.0.0","resolved":"https://registry.npmjs.org/left/-/left-1.0.0.tgz","integrity":"sha512-x"}"#
        try put(d + "/package.json", #"{"name":"web","dependencies":{"left":"1.0.0"}}"#)
        try put(d + "/package-lock.json", #"{"lockfileVersion":3,"packages":{"":{"name":"web","dependencies":{"left":"1.0.0"}},\#(e)}}"#)
        try put(d + "/node_modules/left/package.json", #"{"name":"left","version":"1.0.0"}"#, age: 7200)
        try put(d + "/node_modules/left/index.js", "orig", age: 7200)
        try put(d + "/node_modules/.package-lock.json", #"{"lockfileVersion":3,"packages":{\#(e)}}"#, age: 7200)
        Originals.shared.remember("sha512-x", snapshot(box + "/" + d + "/node_modules/left"))
        return box + "/" + d + "/node_modules"
    }
    func testNodeEditedMinutesAfterInstall() throws {
        let nm = try node(); isSafe(nm)
        try put("web/node_modules/left/index.js", "my fix"); try stamp(nm + "/left/index.js", 7200 - 1800)
        notSafe(nm, "package source hand-edited 30 minutes after the install")
    }
    func testNodeOwnFileInPackageMinutesAfterInstall() throws {
        let nm = try node(); try put("web/node_modules/left/my-notes.txt", "mine", age: 7200 - 1800)
        notSafe(nm, "own notes added inside a package 30 minutes after the install")
    }
    func testNodeHiddenFolderWithOwnFiles() throws {
        let nm = try node(); try put("web/node_modules/.mywork/thesis.txt", "mine")
        notSafe(nm, "own hidden folder in node_modules")
    }
    func testNodeHiddenFileWithSecrets() throws {
        let nm = try node(); try put("web/node_modules/.env", "SECRET=1"); notSafe(nm, "own .env in node_modules")
    }
    func testNodeEditedNonListedExtension() throws {
        let nm = try node(); try put("web/node_modules/left/native.py", "orig", age: 7200); try put("web/node_modules/left/native.py", "my fix now")
        try FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: nm + "/left/native.py")
        notSafe(nm, "package .py file edited two hours after install")
    }
    func testNodeWorkspaceChildWithOwnPackage() throws {
        try put("mono/package.json", #"{"name":"mono","workspaces":["packages/*"]}"#)
        try put("mono/package-lock.json", #"{"lockfileVersion":3,"packages":{"":{"name":"mono"}}}"#)
        try put("mono/packages/a/package.json", #"{"name":"a"}"#)
        try put("mono/packages/a/node_modules/mylib/index.js", "my only copy")
        try put("mono/packages/a/node_modules/wedding.jpg", "photo")
        notSafe(box + "/mono/packages/a/node_modules", "workspace child node_modules holding own files that no lockfile lists")
    }
    func testNodeLockfileHasOtherVersion() throws {
        let nm = try node()
        try put("web/package-lock.json", #"{"lockfileVersion":3,"packages":{"":{"name":"web"},"node_modules/left":{"version":"9.0.0","resolved":"https://registry.npmjs.org/left/-/left-9.0.0.tgz"}}}"#)
        notSafe(nm, "installed left 1.0.0 but the lockfile would bring 9.0.0")
    }

    // MARK: cargo
    func cargo() throws -> String {
        try put("rs/Cargo.toml", "[package]\nname='x'"); try put("rs/Cargo.lock", "version = 4"); try put("rs/src/main.rs", "fn main(){}")
        try put("rs/target/CACHEDIR.TAG"); try put("rs/target/release/.fingerprint/x-0123456789abcdef/lib-x"); try put("rs/target/release/deps/x.rlib", size: 9000)
        return box + "/rs/target"
    }
    func testCargoOwnFiles() throws {
        let t = try cargo(); isSafe(t)
        for f in ["release/results.csv", "release/wedding.jpg", "release/video.mp4", "release/mydata/book.docx", "release/deps/notes.txt", "tmp/my-draft.txt", "doc/handwritten.html", "package/keep.crate", "criterion/bench/base/estimates.json"] {
            try put("rs/target/" + f, "mine"); let s = rules().recheck(t); XCTAssertFalse(s?.tier == .safe && s!.paths.contains { FS.isInside(t + "/" + f, $0) }, "own file target/\(f) would be removed"); try FileManager.default.removeItem(atPath: t + "/" + f)
        }
    }
    func testCargoSourceGone() throws { let t = try cargo(); try FileManager.default.removeItem(atPath: box + "/rs/src"); notSafe(t, "src/ is gone, the compiled program is the only copy") }
    func testCargoMissingPathDependency() throws {
        let t = try cargo()
        try put("rs/Cargo.toml", "[package]\nname='x'\n[dependencies]\ny = { path = '../gone' }"); notSafe(t, "single-quoted path dependency is missing")
    }

    // MARK: swift
    func testSwiftBuild() throws {
        try put("sw/Package.swift", "// x"); try put("sw/Sources/a/a.swift"); try put("sw/.build/workspace-state.json"); try put("sw/.build/debug.yaml"); try put("sw/.build/debug/a.o", size: 9000)
        let b = box + "/sw/.build" // Swift builds are always "your call" now
        for f in ["notes.md", "debug/data.sqlite", "checkouts/dep/Sources/myfix.swift", "mywork/novel.docx"] {
            try put("sw/.build/" + f, "mine"); notSafe(b, "own file .build/\(f)"); try FileManager.default.removeItem(atPath: b + "/" + f)
        }
        try FileManager.default.removeItem(atPath: box + "/sw/Sources"); notSafe(b, "Sources is gone")
    }

    // MARK: web
    func testWebBuildsWithOwnFiles() throws {
        for (dir, pkg) in [(".next", #""next""#), (".nuxt", "nuxt"), (".svelte-kit", "@sveltejs/kit"), (".turbo", ""), (".angular", "@angular"), (".parcel-cache", "parcel")] {
            let r = "w" + dir
            try put(r + "/package.json", "{\"dependencies\":{\(pkg)}}"); try put(r + "/pages/index.js"); try put("\(r)/\(dir)/BUILD_ID"); try put("\(r)/\(dir)/cache/a", size: 9000)
            try put("\(r)/\(dir)/my-notes.txt", "mine"); notSafe("\(box)/\(r)/\(dir)", "own file in \(dir)")
        }
    }
    func testNextWithoutSource() throws {
        try put("dep/package.json", #"{"dependencies":{"next":"15"}}"#); try put("dep/.next/BUILD_ID"); try put("dep/.next/server/app.js", size: 9000)
        notSafe(box + "/dep/.next", "deployed copy: only .next and package.json, no source to rebuild from")
    }

    // MARK: python caches
    func testPyToolCacheOwnFiles() throws {
        for d in [".pytest_cache", ".mypy_cache", ".ruff_cache"] {
            try put("p/\(d)/.gitignore", "*"); try put("p/\(d)/CACHEDIR.TAG"); try put("p/\(d)/my-notes.docx", "mine"); notSafe(box + "/p/\(d)", "own file in \(d)")
        }
    }
    func testPycacheOwnFiles() throws {
        try put("q/a.py"); try put("q/__pycache__/a.cpython-312.pyc", size: 5000); isSafe(box + "/q/__pycache__")
        try put("q/__pycache__/a.notes.txt", "mine"); notSafe(box + "/q/__pycache__", "own text file")
        try FileManager.default.removeItem(atPath: box + "/q/__pycache__/a.notes.txt")
        try put("q/__pycache__/a.dir.pyc/thesis.txt", "mine"); notSafe(box + "/q/__pycache__", "folder with own file, named like a .pyc")
    }

    // MARK: venv
    func venv(_ req: String = "six==1.16.0\n") throws -> String {
        let sp = "py/.venv/lib/python3.12/site-packages"
        try put("py/.venv/pyvenv.cfg", "version = 3.12.1\n"); try put("py/.venv/bin/python")
        try put(sp + "/six.py", "orig", age: 7200); try put(sp + "/six-1.16.0.dist-info/METADATA", "Name: six\nVersion: 1.16.0\n", age: 7200)
        try put(sp + "/six-1.16.0.dist-info/RECORD", "six.py,,\nsix-1.16.0.dist-info/METADATA,,\nsix-1.16.0.dist-info/RECORD,,\ndata.json,,\n")
        try stamp(box + "/" + sp + "/six-1.16.0.dist-info", 7200)
        try put("py/requirements.txt", req)
        return box + "/py/.venv"
    }
    func testVenvOtherVersionPinned() throws { let v = try venv(); isSafe(v); try put("py/requirements.txt", "six==1.10.0\n"); notSafe(v, "requirements pins six 1.10.0, installed is 1.16.0") }
    func testVenvEditedMinutesAfterInstall() throws {
        let v = try venv(), f = v + "/lib/python3.12/site-packages/six.py"
        try "my fix".write(toFile: f, atomically: false, encoding: .utf8); try stamp(f, 7200 - 1800); notSafe(v, "package edited 30 minutes after install")
    }
    func testVenvEditedDataFile() throws { let v = try venv(); try put("py/.venv/lib/python3.12/site-packages/data.json", "edited by hand"); notSafe(v, "package data file edited two hours after install") }
    func testVenvOwnFilesInBlindSpots() throws {
        let v = try venv()
        for f in ["bin/python-my-script.py", "bin/activate-prod-secrets.sh", "lib/python3.12/site-packages/__pycache__/mine.txt", "lib/python3.12/site-packages/onlycopy.pyc"] {
            try put("py/.venv/" + f, "mine"); notSafe(v, "own file .venv/\(f)"); try FileManager.default.removeItem(atPath: v + "/" + f)
        }
    }
    func testVenvUnpinnedTransitive() throws {
        let v = try venv("flask==3.0.0\n"), sp = "py/.venv/lib/python3.12/site-packages"
        try put(sp + "/flask-3.0.0.dist-info/METADATA", "Name: flask\nVersion: 3.0.0\nRequires-Dist: six\n"); try put(sp + "/flask-3.0.0.dist-info/RECORD", "flask-3.0.0.dist-info/METADATA,,\nflask-3.0.0.dist-info/RECORD,,\n")
        notSafe(v, "dependency six is installed but pinned nowhere; README promises every package is pinned")
    }
    func testVenvLocalWheel() throws {
        let v = try venv(); let whl = try put("wheels/six.whl")
        try put("py/.venv/lib/python3.12/site-packages/six-1.16.0.dist-info/direct_url.json", "{\"url\":\"file://\(whl)\",\"archive_info\":{}}")
        try put("py/.venv/lib/python3.12/site-packages/six-1.16.0.dist-info/RECORD", "six.py,,\nsix-1.16.0.dist-info/METADATA,,\nsix-1.16.0.dist-info/RECORD,,\nsix-1.16.0.dist-info/direct_url.json,,\n")
        notSafe(v, "private package installed from a local wheel; the listed command would look for it on PyPI")
    }

    // MARK: video
    func testVideoCachesWithOwnMedia() throws {
        try put("film/CacheClip/wedding.mov", size: 90_000); notSafe(box + "/film/CacheClip", "a folder merely named CacheClip with only an own .mov")
        try put("film/Adobe Premiere Pro Video Previews/final-export.mp4", size: 90_000); notSafe(box + "/film/Adobe Premiere Pro Video Previews", "own .mp4, no Premiere project near")
        try put("film/L.fcpbundle/ev/Render Files/my-only-interview.mov", size: 90_000); notSafe(box + "/film/L.fcpbundle/ev/Render Files", "own movie in a Final Cut render folder")
        try put("film/scene/partial_movie_files/partial_movie_file_list.txt"); try put("film/scene/partial_movie_files/wedding.mp4", size: 90_000); try put("film/scene/other.mp4")
        notSafe(box + "/film/scene/partial_movie_files", "own movie, unrelated video next to it, scene script absent")
    }

    // MARK: home table
    func testHomeCachesWithIrreplaceableContent() throws {
        try put("home/Library/Caches/ms-playwright/chromium-1/x", size: 9000); try put("home/Library/Caches/ms-playwright/chromium-1/INSTALLATION_COMPLETE"); isSafe(home + "/Library/Caches/ms-playwright")
        try put("home/Library/Caches/ms-playwright/mcp-chrome-abc123/Default/Cookies", size: 9000)
        notSafe(home + "/Library/Caches/ms-playwright", "Playwright MCP keeps a browser profile with logins here")
        for d in [".npm/_cacache", ".npm/_npx", "Library/Caches/pip", "Library/Caches/Homebrew", ".cache/uv", ".cargo/registry/src", ".cargo/git/checkouts", ".gradle/caches", "Library/Caches/go-build", "Library/Application Support/Adobe/Common/Media Cache Files"] {
            try put("home/\(d)/my thesis/thesis.docx", size: 9000); notSafe(home + "/" + d, "own document in ~/\(d)")
        }
    }
    func testDerivedData() throws {
        let d = home + "/Library/Developer/Xcode/DerivedData/App-abc", r = "home/Library/Developer/Xcode/DerivedData/App-abc"
        try put(r + "/info.plist", "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>WorkspacePath</key><string>\(box)/gone/App.xcodeproj</string></dict></plist>")
        try put(r + "/Build/Products/Release/App.app/Contents/MacOS/App", size: 9000)
        notSafe(d, "project is gone, the built app is the only copy")
    }

    // MARK: links, names
    func testLinksAndNames() throws {
        for n in ["sp ace", "quo'te\"", "new\nline", "-rf", "ü\u{0308}né", "a[b]*?", "$(x)`y`"] {
            let nm = try node("odd/" + n); isSafe(nm)
            let root = box + "/odd/" + n
            git(["init", "-q"], root); git(["add", "-f", "node_modules/left/index.js"], root)
            notSafe(nm, "tracked, in a project named \(n.debugDescription)")
        }
        let real = try node("orig"); try FileManager.default.createDirectory(atPath: box + "/ln", withIntermediateDirectories: true); try put("ln/package.json", "{}")
        try FileManager.default.createSymbolicLink(atPath: box + "/ln/node_modules", withDestinationPath: real)
        XCTAssertNil(rules().recheck(box + "/ln/node_modules"))
    }

    // MARK: remover
    func testTrashingALinkLeavesItsTarget() throws {
        let f = try put("target/precious.txt", "keep")
        for (i, l) in [(0, FS.parent(f)), (1, f)] {
            let p = box + "/link\(i)"; try FileManager.default.createSymbolicLink(atPath: p, withDestinationPath: l)
            let r = try remover.trash(p, bytes: 0, reclaim: 0, label: "l")
            XCTAssertEqual(FS.text(f), "keep"); XCTAssertFalse(FS.exists(p)); XCTAssertEqual(r.inode, Remover.identity(r.trashed)?.inode)
            try remover.putBack(r); XCTAssertTrue(FS.exists(p))
            let r2 = try remover.trash(p, bytes: 0, reclaim: 0, label: "l"); try remover.free(r2); XCTAssertEqual(FS.text(f), "keep")
        }
    }
    func testFreeWithReadOnlyAndLinksDoesNotTouchOutside() throws {
        let f = try put("outside/precious.txt", "keep"); chmod(FS.parent(f), 0o555)
        try put("ro/sub/a"); try FileManager.default.createSymbolicLink(atPath: box + "/ro/sub/l", withDestinationPath: FS.parent(f)); chmod(box + "/ro/sub", 0o555)
        let r = try remover.trash(box + "/ro", bytes: 0, reclaim: 0, label: "ro"); try remover.free(r)
        XCTAssertFalse(FS.exists(r.trashed)); XCTAssertEqual(FS.text(f), "keep"); XCTAssertEqual(FS.info(FS.parent(f))!.st_mode & 0o777, 0o555); chmod(FS.parent(f), 0o755)
    }
    func testTwoProcessesKeepEachOthersHistory() throws {
        let other = Remover(support: URL(fileURLWithPath: support))
        let a = try remover.trash(try put("two/a"), bytes: 0, reclaim: 0, label: "a"); let b = try other.trash(try put("two/b"), bytes: 0, reclaim: 0, label: "b")
        let ids = Set(Remover(support: URL(fileURLWithPath: support)).history.map(\.id)); try? other.free(b)
        XCTAssertTrue(ids.contains(a.id) && ids.contains(b.id), "history of one process was overwritten by the other")
    }

    // MARK: git
    func repo() throws -> (w: String, bare: String) {
        let bare = box + "/remote.git", w = box + "/work"
        try FileManager.default.createDirectory(atPath: w, withIntermediateDirectories: true)
        git(["init", "-q", "--bare", "-b", "main", bare], box); git(["config", "uploadpack.allowAnySHA1InWant", "true"], bare)
        git(["init", "-q", "-b", "main"], w); git(["remote", "add", "origin", "file://" + bare], w); git(["config", "user.name", "t"], w); git(["config", "user.email", "t@example.invalid"], w)
        for i in 0..<3 { try put("work/f.txt", "v\(i)"); git(["add", "."], w); git(["commit", "-qm", "c\(i)"], w) }
        git(["push", "-q", "-u", "origin", "main"], w); git(["fetch", "-q"], w); return (w, bare)
    }
    func testPutBackAfterTrimKeepsNewWork() throws {
        let (w, _) = try repo(), r = try remover.trimGit(w, bytes: 0)
        git(["checkout", "-q", "-b", "feature"], w); try put("work/new.txt", "work done after the trim"); git(["add", "."], w); git(["commit", "-qm", "feature work"], w)
        let c = git(["rev-parse", "HEAD"], w).out.trimmingCharacters(in: .whitespacesAndNewlines)
        git(["checkout", "-q", "main"], w)
        do { try remover.putBack(r) } catch { return } // refusing is right
        XCTAssertTrue(Git.run(["cat-file", "-e", c], in: w).ok, "DATA LOSS: put back erased commit \(c) on branch feature")
    }
    func testPutBackAfterTrimKeepsNewStash() throws {
        let (w, _) = try repo(), r = try remover.trimGit(w, bytes: 0)
        try put("work/f.txt", "unsaved idea"); git(["stash", "-q"], w)
        do { try remover.putBack(r) } catch { return }
        XCTAssertFalse(git(["stash", "list"], w).out.isEmpty, "DATA LOSS: put back erased a stash made after the trim")
    }
    func testTrimRefusesBranchDeletedOnServer() throws {
        let (w, bare) = try repo()
        git(["checkout", "-q", "-b", "feature"], w); try put("work/g.txt", "g"); git(["add", "."], w); git(["commit", "-qm", "feat"], w); git(["push", "-q", "origin", "feature"], w)
        let c = git(["rev-parse", "HEAD"], w).out.trimmingCharacters(in: .whitespacesAndNewlines)
        git(["checkout", "-q", "main"], w); git(["branch", "-qD", "feature"], w); git(["update-ref", "-d", "refs/heads/feature"], bare)
        guard let r = try? remover.trimGit(w, bytes: 0) else { return }
        XCTFail("trimmed although commit \(c.prefix(8)) is on no server branch any more; in new history: \(Git.run(["cat-file", "-e", c], in: w).ok). \(r.label)")
    }
    func testTrimRefusesCustomRef() throws {
        let (w, _) = try repo(), t = git(["rev-parse", "HEAD^{tree}"], w).out.trimmingCharacters(in: .newlines)
        let c = git(["commit-tree", t, "-m", "backup"], w).out.trimmingCharacters(in: .newlines); git(["update-ref", "refs/backup/mine", c], w)
        XCTAssertThrowsError(try remover.trimGit(w, bytes: 0), "refs/backup/mine exists only locally")
    }
    func testTrimKeepsStagedContent() throws {
        let (w, _) = try repo(); try put("work/f.txt", "staged version"); git(["add", "f.txt"], w); try put("work/f.txt", "later version")
        guard (try? remover.trimGit(w, bytes: 0)) != nil else { return }
        XCTAssertEqual(Git.run(["show", ":f.txt"], in: w).out, "staged version", "staged content lost by the trim")
    }
    func testTrimRefusals() throws {
        let (w, _) = try repo()
        try put("work/f.txt", "s"); git(["stash", "-q"], w); XCTAssertThrowsError(try remover.trimGit(w, bytes: 0), "stash"); git(["stash", "drop", "-q"], w)
        git(["checkout", "-q", "--detach"], w); XCTAssertThrowsError(try remover.trimGit(w, bytes: 0), "detached"); git(["checkout", "-q", "main"], w)
        git(["worktree", "add", "-q", box + "/wt", "-b", "x"], w); XCTAssertThrowsError(try remover.trimGit(w, bytes: 0), "worktree")
    }

    // MARK: requirements, assessor
    func testRequirementsNeverReplacesUserEdits() throws {
        let v = try venv("# mine\n"); _ = try PythonEnv(path: v)!.writeRequirements(project: box + "/py")
        let p = box + "/py/requirements-exact.txt"; let edited = FS.text(p)! + "my-private-package==1.0  # added by me\n"
        try edited.write(toFile: p, atomically: true, encoding: .utf8); _ = try PythonEnv(path: v)!.writeRequirements(project: box + "/py")
        XCTAssertTrue(FS.text(p)!.contains("added by me"), "a generated file the person then edited was overwritten")
    }
    func testAssessorSeesUncommittedWorkInPartOfARepo() throws {
        let (w, _) = try repo(); try put("work/src/novel.txt", "never committed")
        let sc = Scanner(path: w), d = DispatchSemaphore(value: 0); sc.onFinish = { _ in d.signal() }; sc.start(); d.wait()
        let a = Assessor.assess(w + "/src", tree: sc.tree, inUse: InUse(uses: [], reliable: true), refs: References(home: home))
        XCTAssertFalse(a.warnings.isEmpty, "no warning: src/ holds files that exist nowhere in git")
    }
    func testScannerSurvivesSpecialFiles() throws {
        try put("sp/a"); mkfifo(box + "/sp/fifo", 0o644); try put("sp/node_modules/x", size: 5000); mkfifo(box + "/sp/package.json", 0o644)
        let done = expectation(description: "analysis ends"); let s = ScanSession(path: box + "/sp", home: home); s.onDone = { done.fulfill() }; s.start(); wait(for: [done], timeout: 15)
    }

    // MARK: explain()
    /// Full Disk Access cannot help in any of these, so the app must not send the person there.
    func refusal(_ p: String, _ why: String, line: UInt = #line) {
        do { let r = try remover.trash(p, bytes: 0, reclaim: 0, label: "x"); print("EXPLAIN \(why): moved without trouble"); try? remover.putBack(r) }
        catch { print("EXPLAIN \(why): \(error.localizedDescription)"); XCTAssertFalse(error.localizedDescription.contains(Remover.privacyHint), "WRONG ADVICE for \(why): \(error.localizedDescription)", line: line); XCTAssertTrue(FS.exists(p)) }
    }
    func testExplainLockedParent() throws { let p = try put("lk/a"); chflags(FS.parent(p), UInt32(UF_IMMUTABLE)); defer { chflags(FS.parent(p), 0) }; refusal(p, "locked parent folder") }
    func testExplainReadOnlyParent() throws { let p = try put("rp/a"); chmod(FS.parent(p), 0o555); defer { chmod(FS.parent(p), 0o755) }; refusal(p, "read-only parent folder") }
    func testExplainReadOnlyFolder() throws { let p = FS.parent(try put("rf/in/a")); chmod(p, 0o555); defer { chmod(p, 0o755) }; refusal(p, "own folder without write permission") }
    func testExplainDenyDelete() throws {
        let p = try put("acl/a"); XCTAssertTrue(Shell.run("/bin/chmod", ["+a", "everyone deny delete", p]).ok); XCTAssertTrue(Shell.run("/bin/chmod", ["+a", "everyone deny delete_child", FS.parent(p)]).ok)
        defer { _ = Shell.run("/bin/chmod", ["-N", p, FS.parent(p)]) }; refusal(p, "access list that denies deletion")
    }

    // MARK: timing. Read-only on the real home folder; run with VALIDATOR_HOME=1.
    /// The app calls tree.locked on the main thread, so the longest time the lock is held is the longest freeze.
    func testLongestLockHold() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["VALIDATOR_HOME"] == nil)
        let sc = Scanner(path: FS.home), d = DispatchSemaphore(value: 0); sc.onFinish = { _ in d.signal() }; sc.start(); d.wait(); let t = sc.tree
        func worst(_ name: String, _ work: @escaping @Sendable () -> Void) {
            let end = DispatchSemaphore(value: 0); var longest = 0.0, finished = false
            DispatchQueue.global().async { work(); end.signal() }
            while !finished { let a = Date(); t.locked {}; longest = max(longest, Date().timeIntervalSince(a)); finished = end.wait(timeout: .now() + 0.001) == .success }
            print("LOCK \(name): longest wait \(String(format: "%.3f", longest)) s, files \(t.root.fileCount)")
        }
        worst("search") { _ = t.search("invoice", limit: 1000) }
        worst("largest") { _ = t.largestFiles(limit: 500) { _ in true } }
        worst("reclaimable(all)") { _ = t.reclaimable(paths: [t.rootPath]) }
    }
}
