import XCTest
import CryptoKit
@testable import DiskCore

/// Everything here works on throwaway folders. Items that reach the real Trash are erased again by the test that put them there.
final class DiskCoreTests: XCTestCase {
    var box = "", support = ""
    var remover: Remover!
    let free = InUse(uses: [], reliable: true)

    override func setUpWithError() throws {
        box = Scanner.canonical(NSTemporaryDirectory()) + "/dstest-" + UUID().uuidString
        support = box + "-support"
        try FileManager.default.createDirectory(atPath: box, withIntermediateDirectories: true)
        remover = Remover(support: URL(fileURLWithPath: support))
    }
    override func tearDownWithError() throws {
        for r in remover.history where r.state == .inTrash { try? remover.free(r) }
        try? FileManager.default.removeItem(atPath: box)
        try? FileManager.default.removeItem(atPath: support)
    }

    // MARK: helpers
    @discardableResult func put(_ rel: String, _ text: String = "x", size: Int = 0) throws -> String {
        let p = box + "/" + rel
        try FileManager.default.createDirectory(atPath: FS.parent(p), withIntermediateDirectories: true)
        try (size > 0 ? Data((0..<size).map { _ in UInt8.random(in: 0...255) }) : Data(text.utf8)).write(to: URL(fileURLWithPath: p))
        return p
    }
    @discardableResult func git(_ a: [String], _ dir: String) -> Shell.Output {
        let r = Git.run(["-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"] + a, in: dir)
        XCTAssertTrue(r.ok, "git \(a): \(r.err)"); return r
    }
    func scan(_ p: String) -> FileTree {
        let s = Scanner(path: p), d = DispatchSemaphore(value: 0)
        s.onFinish = { _ in d.signal() }; s.start(); d.wait(); return s.tree
    }
    func rules(_ u: InUse? = nil) -> Rules { Rules(home: box + "/nohome", inUse: u ?? free, refs: References(home: box + "/nohome")) }
    func du(_ p: String) -> Int64 { Int64(Shell.run("/usr/bin/du", ["-sk", p]).out.split(separator: "\t")[0])! * 1024 }

    // MARK: scanner
    func testTotalsMatchDuAndSymlinksAreNotFollowed() throws {
        for i in 0..<300 { try put("a/d\(i % 7)/f\(i).bin", size: 5000 + i) }
        try put("outside/big.bin", size: 900_000)
        try FileManager.default.createSymbolicLink(atPath: box + "/a/link", withDestinationPath: box + "/outside")
        let t = scan(box + "/a")
        XCTAssertEqual(t.root.fileCount, 301)
        XCTAssertLessThanOrEqual(abs(t.root.alloc - du(box + "/a")), 64 * 1024)
    }
    func testHardLinksAndClonesAreNotPromised() throws {
        let a = try put("p/one/a.bin", size: 3_000_000)
        try FileManager.default.createDirectory(atPath: box + "/p/two", withIntermediateDirectories: true)
        XCTAssertEqual(link(a, box + "/p/two/a.bin"), 0)
        let c = try put("p/one/c.bin", size: 3_000_000)
        XCTAssertEqual(clonefile(c, box + "/p/two/c.bin", 0), 0)
        let t = scan(box + "/p")
        XCTAssertLessThan(t.reclaimable(paths: [box + "/p/one"]), 200_000)
        XCTAssertGreaterThan(t.reclaimable(paths: [box + "/p/one", box + "/p/two"]), 5_900_000)
    }
    func testRemovingKeepsTotalsRight() throws {
        try put("r/x/1.bin", size: 50_000); try put("r/x/y/2.bin", size: 70_000); try put("r/z/3.bin", size: 90_000)
        let t = scan(box + "/r")
        t.setMark(.safe, at: box + "/r/x"); t.setMark(.safe, at: box + "/r/x/y")
        XCTAssertEqual(t.root.clearable, t.locked { t.node(at: self.box + "/r/x")!.alloc })
        t.remove(path: box + "/r/x/1.bin"); t.remove(path: box + "/r/x/y"); t.remove(path: box + "/r/x")
        let again = scan(box + "/r/z")
        XCTAssertEqual(t.root.clearable, 0); XCTAssertEqual(t.root.fileCount, 1); XCTAssertEqual(t.root.alloc, again.root.alloc)
    }
    func testTreemapStaysInsideAndHandlesOddSizes() throws {
        for i in 0..<60 { try put("m/a/b/c/f\(i).mp4", size: 4096 * (i + 1)) }
        let t = scan(box + "/m")
        for size in [CGSize(width: 900, height: 400), CGSize(width: 1, height: 1), .zero, CGSize(width: 30, height: 2000)] {
            let r = CGRect(origin: .zero, size: size)
            for tile in Treemap.layout(tree: t, node: t.root, path: t.rootPath, in: r) {
                XCTAssertTrue(r.insetBy(dx: -0.5, dy: -0.5).contains(tile.rect), "\(tile.rect) outside \(r)")
                XCTAssertTrue(tile.rect.width.isFinite && tile.rect.height.isFinite)
            }
        }
    }

    // MARK: guardrails
    func testGuardrails() throws {
        let h = FS.home
        for p in ["/", "/System", "/usr/bin", "/Users", h, h + "/Library", h + "/Documents", h + "/DOCUMENTS", h + "/Downloads", h + "/.ssh", h + "/Library/Caches",
                  h + "/Library/Keychains", h + "/Downloads/../Documents", "/Applications", "/Volumes", "relative", h + "/.Trash"] {
            XCTAssertNotNil(Guardrail.blockReason(p), p)
        }
        XCTAssertNil(Guardrail.blockReason(try put("ok.txt")))
        // A link that leads into a protected place must not get around the limits.
        try FileManager.default.createSymbolicLink(atPath: box + "/h", withDestinationPath: h)
        XCTAssertNotNil(Guardrail.blockReason(box + "/h/Documents"))
    }

    // MARK: trash, put back, free
    func testTrashPutBackAndFree() throws {
        let p = try put("t/keep/file.txt", "hello"), dir = FS.parent(p)
        let r = try remover.trash(dir, bytes: 1, reclaim: 1, label: "keep")
        XCTAssertFalse(FS.exists(dir)); XCTAssertTrue(FS.exists(r.trashed))
        try remover.putBack(r)
        XCTAssertEqual(FS.text(p), "hello"); XCTAssertEqual(remover.history[0].state, .putBack)
        let r2 = try remover.trash(dir, bytes: 1, reclaim: 1, label: "keep")
        try remover.free(r2)
        XCTAssertFalse(FS.exists(r2.trashed)); XCTAssertEqual(remover.history[0].state, .freed)
        XCTAssertThrowsError(try remover.free(r2)); XCTAssertThrowsError(try remover.putBack(r2))
        XCTAssertEqual(Remover(support: URL(fileURLWithPath: support)).history.count, 2)
    }
    func testRefusalsAreExplained() throws {
        let p = try put("t/locked.txt")
        XCTAssertEqual(chflags(p, UInt32(UF_IMMUTABLE)), 0); defer { chflags(p, 0) }
        XCTAssertThrowsError(try remover.trash(p, bytes: 1, reclaim: 1, label: "l")) { XCTAssertTrue($0.localizedDescription.contains("locked"), $0.localizedDescription) }
        XCTAssertTrue(FS.exists(p)); XCTAssertTrue(remover.history.isEmpty)
        let q = try put("t/plain.txt")
        XCTAssertTrue(Remover.explain(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError), q).localizedDescription.contains(Remover.privacyHint))
    }
    func testPutBackNeverOverwrites() throws {
        let p = try put("t/new.txt", "old")
        let r = try remover.trash(p, bytes: 1, reclaim: 1, label: "n")
        try put("t/new.txt", "newer")
        XCTAssertThrowsError(try remover.putBack(r)); XCTAssertEqual(FS.text(p), "newer"); XCTAssertTrue(FS.exists(r.trashed))
    }
    func testReusedTrashNameIsNeverTouched() throws {
        let name = "dstest-reuse-" + UUID().uuidString
        let a = try remover.trash(try put("a/" + name, "A"), bytes: 1, reclaim: 1, label: "a")
        try FileManager.default.removeItem(atPath: a.trashed)          // emptied in Finder
        let b = try remover.trash(try put("b/" + name, "B"), bytes: 1, reclaim: 1, label: "b")
        XCTAssertEqual(a.trashed, b.trashed, "the Trash should reuse the name")
        remover.refresh()
        XCTAssertEqual(remover.history.first { $0.id == a.id }?.state, .missing)
        XCTAssertEqual(remover.history.first { $0.id == b.id }?.state, .inTrash)
        XCTAssertThrowsError(try remover.putBack(a)); XCTAssertThrowsError(try remover.free(a))
        XCTAssertEqual(FS.text(b.trashed), "B")
    }
    func testReplacedItemIsRefused() throws {
        let p = try put("s/f", "1"), id = Remover.identity(p)
        try FileManager.default.moveItem(atPath: p, toPath: p + ".moved"); try put("s/f", "2")
        XCTAssertThrowsError(try remover.trash(p, expected: id, bytes: 1, reclaim: 1, label: "f")); XCTAssertEqual(FS.text(p), "2")
    }

    // MARK: rules
    func node(_ extraLock: Bool = true) throws -> String {
        try put("web/package.json", #"{"name":"web","dependencies":{"left":"1.0.0"}}"#)
        if extraLock { try put("web/package-lock.json", #"{"lockfileVersion":3,"packages":{"":{"name":"web","dependencies":{"left":"1.0.0"}},"node_modules/left":{"version":"1.0.0","resolved":"https://registry.npmjs.org/left/-/left-1.0.0.tgz","integrity":"sha512-x"}}}"#) }
        try put("web/node_modules/left/package.json", #"{"name":"left","version":"1.0.0"}"#)
        try put("web/node_modules/left/index.js", size: 5000)
        try put("web/node_modules/.package-lock.json", #"{"lockfileVersion":3,"packages":{"node_modules/left":{"version":"1.0.0","resolved":"https://registry.npmjs.org/left/-/left-1.0.0.tgz","integrity":"sha512-x"}}}"#)
        Originals.shared.remember("sha512-x", snapshot(box + "/web/node_modules/left"))
        return box + "/web/node_modules"
    }
    func testEveryFileIsComparedWithThePublishedPackage() throws {
        // A real archive in a real npm cache, with one path too long for the classic tar header.
        let long = "deep/" + String(repeating: "folder-with-a-long-name/", count: 9) + "file.js"
        try put("src/package/package.json", #"{"name":"left","version":"1.0.0"}"#); try put("src/package/index.js", "original"); try put("src/package/" + long, "deep")
        XCTAssertTrue(Shell.run("/usr/bin/tar", ["-czf", box + "/left.tgz", "-C", box + "/src", "package"]).ok)
        let gz = try Data(contentsOf: URL(fileURLWithPath: box + "/left.tgz")), sum = Data(SHA512.hash(data: gz)), hex = sum.map { String(format: "%02x", $0) }.joined()
        let slot = "nohome/.npm/_cacache/content-v2/sha512/\(hex.prefix(2))/\(hex.dropFirst(2).prefix(2))/\(hex.dropFirst(4))"
        try put(slot); try gz.write(to: URL(fileURLWithPath: box + "/" + slot))
        let e = "\"node_modules/left\":{\"version\":\"1.0.0\",\"resolved\":\"https://registry.npmjs.org/left/-/left-1.0.0.tgz\",\"integrity\":\"sha512-\(sum.base64EncodedString())\"}"
        try put("web/package.json", #"{"name":"web","dependencies":{"left":"1.0.0"}}"#)
        try put("web/package-lock.json", "{\"lockfileVersion\":3,\"packages\":{\"\":{\"name\":\"web\",\"dependencies\":{\"left\":\"1.0.0\"}},\(e)}}")
        try FileManager.default.createDirectory(atPath: box + "/web/node_modules", withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: box + "/src/package", toPath: box + "/web/node_modules/left")
        try put("web/node_modules/.package-lock.json", "{\"packages\":{\(e)}}")
        let nm = box + "/web/node_modules"
        XCTAssertEqual(rules().recheck(nm)?.tier, .safe, "\(rules().recheck(nm)?.cautions ?? [])")
        for f in ["index.js", long, "extra.txt"] {
            let old = FS.text(nm + "/left/" + f)
            try put("web/node_modules/left/" + f, "0riginal"); XCTAssertEqual(rules().recheck(nm)?.tier, .review, f)
            if let old { try put("web/node_modules/left/" + f, old) } else { try FileManager.default.removeItem(atPath: nm + "/left/" + f) }
        }
        XCTAssertEqual(rules().recheck(nm)?.tier, .safe)
        // Without the original there is no proof, and the app offers to fetch it.
        let other = "\"node_modules/left\":{\"version\":\"1.0.0\",\"resolved\":\"https://registry.npmjs.org/left/-/left-1.0.0.tgz\",\"integrity\":\"sha512-\(Data(repeating: 1, count: 64).base64EncodedString())\"}"
        for p in ["web/package-lock.json", "web/node_modules/.package-lock.json"] { try put(p, FS.text(box + "/" + p)!.replacingOccurrences(of: e, with: other)) }
        let s = rules().recheck(nm); XCTAssertEqual(s?.tier, .review); XCTAssertEqual(s?.missingOriginals.count, 1)
    }
    func testArchiveWithWrongChecksumIsNoOriginal() { XCTAssertFalse(Originals.fits(Data("x".utf8), "sha512-AAAA")); XCTAssertFalse(Originals.fits(Data("x".utf8), "")); XCTAssertNil(Originals.unpack(Data("not an archive".utf8))) }
    func testNodeModulesSafeOnlyWithLockfile() throws {
        let nm = try node()
        let s = try XCTUnwrap(rules().recheck(nm)); XCTAssertEqual(s.tier, .safe, "\(s.cautions)")
        try FileManager.default.removeItem(atPath: box + "/web/package-lock.json")
        XCTAssertEqual(rules().recheck(nm)?.tier, .review)
    }
    func testNodeModulesWithForeignOrTrackedContentIsNotSafe() throws {
        let nm = try node()
        try put("web/node_modules/mine/package.json", #"{"name":"mine","version":"0.0.1"}"#)
        XCTAssertEqual(rules().recheck(nm)?.tier, .review)
        try FileManager.default.removeItem(atPath: nm + "/mine")
        XCTAssertEqual(rules().recheck(nm)?.tier, .safe)
        for own in ["notes.txt", "@me/lib/a.txt", "left/node_modules/own/a.js"] {
            try put("web/node_modules/" + own); XCTAssertEqual(rules().recheck(nm)?.tier, .review, own)
            try FileManager.default.removeItem(atPath: nm + "/" + (own.hasPrefix("@") ? "@me" : own.hasPrefix("left") ? "left/node_modules" : own))
        }
        git(["init", "-q"], box + "/web"); git(["add", "-f", "node_modules/left/index.js"], box + "/web")
        XCTAssertEqual(rules().recheck(nm)?.tier, .review)
    }
    func testInUseBlocksSafeButSpotlightDoesNot() throws {
        let nm = try node(), f = nm + "/left/index.js"
        func with(_ c: String) -> Tier? { rules(InUse(uses: [.init(command: c, path: f, isCwd: false)], reliable: true)).recheck(nm)?.tier }
        XCTAssertEqual(with("node"), .review); XCTAssertEqual(with("mdworker_shared"), .safe); XCTAssertEqual(with("diskSpacer"), .safe)
        XCTAssertEqual(rules(InUse(uses: [], reliable: false)).recheck(nm)?.tier, .review)
    }
    func testObjectionWhenThingsChangeAfterTheScan() throws {
        let nm = try node(), s = try XCTUnwrap(rules().recheck(nm))
        XCTAssertNil(rules().objection(to: s))
        try FileManager.default.removeItem(atPath: box + "/web/package-lock.json")
        XCTAssertNotNil(rules().objection(to: s))
    }
    func testCargoLeavesForeignFoldersAlone() throws {
        try put("rs/Cargo.toml", "[package]\nname='x'"); try put("rs/Cargo.lock", "version = 4"); try put("rs/src/main.rs", "fn main(){}")
        try put("rs/target/CACHEDIR.TAG"); try put("rs/target/release/.fingerprint/x-0123456789abcdef/lib-x"); try put("rs/target/release/deps/x.rlib", size: 9000)
        try put("rs/target/hand-made/App.app/Contents/x", size: 9000)
        let s = try XCTUnwrap(rules().recheck(box + "/rs/target"))
        XCTAssertEqual(s.tier, .safe, "\(s.cautions)"); XCTAssertEqual(s.paths, [box + "/rs/target/release"])
        try put("rs/target/release/notes.md", "mine")
        XCTAssertEqual(rules().recheck(box + "/rs/target")?.tier, .review)
    }
    func testOrdinaryFoldersAreNeverSuggested() throws {
        for n in ["target", "build", "dist", "Photos", "venv", "node_modules", "cache"] { try put("mine/\(n)/wedding.jpg", size: 2_000_000) }
        let s = ScanSession(path: box + "/mine", home: box + "/nohome"), d = DispatchSemaphore(value: 0)
        s.onDone = { d.signal() }; s.start(); d.wait()
        XCTAssertEqual(s.suggestions(minimum: 0).filter { $0.tier == .safe }.map(\.title), [])
    }

    // MARK: python
    func venv() throws -> String {
        let v = box + "/py/.venv", sp = "py/.venv/lib/python3.12/site-packages"
        try put("py/.venv/pyvenv.cfg", "home = /usr/bin\nversion = 3.12.1\n"); try put("py/.venv/bin/python")
        try put(sp + "/six.py"); try put(sp + "/six-1.16.0.dist-info/METADATA", "Metadata-Version: 2.1\r\nName: six\r\nVersion: 1.16.0\r\n")
        try put(sp + "/six-1.16.0.dist-info/RECORD", "six.py,,\nsix-1.16.0.dist-info/METADATA,,\nsix-1.16.0.dist-info/RECORD,,\nsix-1.16.0.dist-info/INSTALLER,,\n"); try put(sp + "/six-1.16.0.dist-info/INSTALLER", "pip")
        return v
    }
    func testVenvWithoutRequirementsIsNotSafeAndExistingFileIsKept() throws {
        let v = try venv()
        XCTAssertEqual(rules().recheck(v)?.tier, .review)
        XCTAssertTrue(try XCTUnwrap(PythonEnv(path: v)).requirementsText().contains("six==1.16.0"))
        try put("py/requirements.txt", "# mine\n")
        let r = try XCTUnwrap(PythonEnv(path: v)).writeRequirements(project: box + "/py")
        XCTAssertEqual(FS.name(r.file), "requirements-exact.txt"); XCTAssertEqual(FS.text(box + "/py/requirements.txt"), "# mine\n")
        XCTAssertTrue(FS.text(r.file)!.contains("six==1.16.0"))
        if r.verified { let s = rules().recheck(v); XCTAssertEqual(s?.tier, .safe, "\(s?.cautions ?? [])") }
    }

    func testVenvWithForeignContentIsNotSafe() throws {
        let v = try venv(), sp = v + "/lib/python3.12/site-packages"
        try PythonEnv(path: v)!.requirementsText(verified: "test").write(toFile: box + "/py/requirements.txt", atomically: true, encoding: .utf8)
        XCTAssertEqual(rules().recheck(v)?.tier, .safe, "\(rules().recheck(v)?.cautions ?? [])")
        for own in [v + "/notes.txt", v + "/mywork/data.csv", sp + "/mymodule/core.py", sp + "/helper.py", v + "/bin/myscript.sh"] {
            try put(String(own.dropFirst(box.count + 1)), "mine")
            XCTAssertEqual(rules().recheck(v)?.tier, .review, own)
            try FileManager.default.removeItem(atPath: own.contains("/mywork/") || own.contains("/mymodule/") ? FS.parent(own) : own)
        }
    }

    // MARK: git
    func repoWithRemote() throws -> String {
        setenv("DISKSPACER_TEST", "1", 1)
        let bare = box + "/remote.git", w = box + "/work"
        try FileManager.default.createDirectory(atPath: w, withIntermediateDirectories: true)
        git(["init", "-q", "--bare", "-b", "main", bare], box); git(["config", "uploadpack.allowAnySHA1InWant", "true"], bare)
        git(["init", "-q", "-b", "main"], w); git(["remote", "add", "origin", "file://" + bare], w)
        for i in 0..<4 { try put("work/f.bin", size: 100_000 + i); git(["add", "."], w); git(["commit", "-qm", "c\(i)"], w) }
        git(["push", "-q", "-u", "origin", "main"], w); git(["fetch", "-q"], w)
        return w
    }
    func testCompactLosesNothing() throws {
        let w = try repoWithRemote(), before = git(["rev-list", "--all"], w).out
        _ = try GitOps(repo: w).compact()
        XCTAssertEqual(git(["rev-list", "--all"], w).out, before); XCTAssertEqual(git(["status", "--porcelain"], w).out, "")
    }
    func testTrimAndUndo() throws {
        let w = try repoWithRemote(), head = git(["rev-parse", "HEAD"], w).out
        let r = try remover.trimGit(w, bytes: 0)
        XCTAssertEqual(git(["rev-list", "--count", "HEAD"], w).out.trimmingCharacters(in: .newlines), "1")
        XCTAssertEqual(git(["rev-parse", "HEAD"], w).out, head); XCTAssertEqual(git(["status", "--porcelain"], w).out, "")
        XCTAssertEqual(FS.list(w).filter { $0.contains("diskspacer") }, [])
        try remover.putBack(r)
        XCTAssertEqual(FS.list(w).filter { $0.contains("diskspacer") } + FS.list(w + "/.git").filter { $0.contains("diskspacer") }, [])
        XCTAssertEqual(git(["rev-list", "--count", "HEAD"], w).out.trimmingCharacters(in: .newlines), "4")
        git(["fsck"], w)
    }
    func testPutBackAfterTrimRefusesStagedFilesAndKeepsTheShortHistory() throws {
        let w = try repoWithRemote(), r = try remover.trimGit(w, bytes: 0)
        try put("work/new.txt", "staged"); git(["add", "new.txt"], w)
        XCTAssertThrowsError(try remover.putBack(r)); XCTAssertEqual(git(["show", ":new.txt"], w).out, "staged")
        git(["rm", "-q", "--cached", "new.txt"], w)
        try remover.putBack(r)
        XCTAssertEqual(remover.history.filter { $0.label.hasPrefix("Short git history") && $0.state == .inTrash }.count, 1)
    }
    func testAppleDataIsBlocked() {
        for p in ["Library/Containers", "Library/Group Containers", "Library/Accounts", "Library/Safari"] where FS.exists(FS.home + "/" + p) { XCTAssertNotNil(Guardrail.blockReason(FS.home + "/" + p), p) }
        for n in ["com.apple.Notes", "com.apple.Safari"] where FS.exists(FS.home + "/Library/Containers/" + n) { XCTAssertNotNil(Guardrail.blockReason(FS.home + "/Library/Containers/" + n), n) }
    }
    func testManualRemovalSeesWorkInsideGeneratedFolders() throws {
        try put("proj/node_modules/mine/.env", "SECRET=1"); try put("proj/node_modules/mine/data.db"); try put("proj/node_modules/mine/a.js")
        git(["init", "-q"], box + "/proj/node_modules/mine")
        let p = box + "/proj/node_modules", a = Assessor.assess(p, tree: FileTree.read(p), inUse: free, refs: References(home: box + "/nohome"))
        XCTAssertEqual(a.warnings.count, 3, "\(a.warnings)")
    }
    func testTrimRefusesLocalWork() throws {
        let w = try repoWithRemote()
        try put("work/g", "new"); git(["add", "."], w); git(["commit", "-qm", "local"], w)
        XCTAssertThrowsError(try remover.trimGit(w, bytes: 0)); XCTAssertEqual(git(["rev-list", "--count", "HEAD"], w).out.trimmingCharacters(in: .newlines), "5")
        XCTAssertFalse(Git.status(w).fullyPushed)
        git(["reset", "-q", "--hard", "origin/main"], w)               // only the reflog knows that commit now
        XCTAssertThrowsError(try remover.trimGit(w, bytes: 0))
        git(["tag", "-a", "v1", "-m", "x"], w)
        XCTAssertThrowsError(try remover.trimGit(w, bytes: 0))
    }
}

/// Checksums of a fixture folder as it is now, to stand in for a published package.
func snapshot(_ dir: String) -> Originals.Files {
    var out: Originals.Files = [:]
    for p in (try? FileManager.default.subpathsOfDirectory(atPath: dir)) ?? [] where FS.isFile(dir + "/" + p) { out[p] = Originals.sha256(dir + "/" + p) }
    return out
}
