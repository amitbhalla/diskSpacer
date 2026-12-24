import XCTest
import CryptoKit
@testable import DiskCore

/// Round 5: attacks on the comparison with published packages (Originals.swift) and the gaps named in round 4.
extension ValidatorTests {
    /// A one-package npm project whose original is a real archive in a real npm cache. `script`: the package has an install script.
    func proven(_ script: Bool = false, _ extra: [String: String] = [:]) throws -> String {
        try put("src/package/package.json", #"{"name":"left","version":"1.0.0"}"#); try put("src/package/index.js", "original"); try put("src/package/lib/a.js", "a")
        for (k, v) in extra { try put("src/package/" + k, v) }
        XCTAssertTrue(Shell.run("/usr/bin/tar", ["-czf", box + "/left.tgz", "-C", box + "/src", "package"]).ok)
        let gz = try Data(contentsOf: URL(fileURLWithPath: box + "/left.tgz")), sum = Data(SHA512.hash(data: gz)), hex = sum.map { String(format: "%02x", $0) }.joined()
        let slot = "home/.npm/_cacache/content-v2/sha512/\(hex.prefix(2))/\(hex.dropFirst(2).prefix(2))/\(hex.dropFirst(4))"
        try put(slot); try gz.write(to: URL(fileURLWithPath: box + "/" + slot))
        let e = "\"node_modules/left\":{\"version\":\"1.0.0\",\"resolved\":\"https://registry.npmjs.org/left/-/left-1.0.0.tgz\",\(script ? "\"hasInstallScript\":true," : "")\"integrity\":\"sha512-\(sum.base64EncodedString())\"}"
        try put("web/package.json", #"{"name":"web","dependencies":{"left":"1.0.0"}}"#); try put("web/package-lock.json", "{\"packages\":{\"\":{\"dependencies\":{\"left\":\"1.0.0\"}},\(e)}}")
        try FileManager.default.createDirectory(atPath: box + "/web/node_modules", withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: box + "/src/package", toPath: box + "/web/node_modules/left"); try put("web/node_modules/.package-lock.json", "{\"packages\":{\(e)}}")
        return box + "/web/node_modules"
    }
    private func eachOwn(_ nm: String, _ files: [String], _ text: String = "mine") throws {
        for f in files { try put("web/node_modules/" + f, text); notSafe(nm, "own file node_modules/\(f)"); try FileManager.default.removeItem(atPath: nm + "/" + f) }
    }
    func testR5EditedAndAddedFiles() throws {
        let nm = try proven(); isSafe(nm)
        try eachOwn(nm, ["left/new.txt", "left/lib/new.js", "left/.npmignore", "left/lib/node_modules/own/x.js", "left/dist/.git-notes", "left/.DS_Store2"])
        try put("web/node_modules/left/lib/a.js", "b"); notSafe(nm, "same-size edit")
    }
    func testR5OwnScriptInBin() throws { let nm = try proven(); try eachOwn(nm, [".bin/deploy.sh", ".bin/thesis.docx"]) }
    func testR5OwnFilesUnderHiddenNames() throws { let nm = try proven(); try eachOwn(nm, [".pnpm/thesis.docx", ".modules.yaml/thesis.docx", ".yarn-integrity", ".pnpm-workspace-state.json"]) }
    func testR5NestedToolFolder() throws { let nm = try proven(); try eachOwn(nm, ["left/node_modules/.cache/thesis.docx", "left/node_modules/.vite/thesis.docx", "left/node_modules/.bin/deploy.sh"]) }
    func testR5EmptyProjectWithOwnBin() throws {
        try put("web/package.json", #"{"name":"web"}"#); try put("web/package-lock.json", #"{"packages":{"":{}}}"#); try put("web/node_modules/.package-lock.json", #"{"packages":{}}"#); try put("web/node_modules/.bin/deploy.sh", size: 9000)
        notSafe(box + "/web/node_modules", "no package at all, only an own script in .bin")
    }
    func testR5OwnProgramInScriptPackage() throws {
        let nm = try proven(true); isSafe(nm)
        try eachOwn(nm, ["left/bin/notes.txt"])
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: nm + "/left/my-own-tool"); notSafe(nm, "own compiled program in a package with an install script")
    }
    func testR5JavaClassPassesAsProgram() throws {
        let nm = try proven(true); try Data([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 65]).write(to: URL(fileURLWithPath: nm + "/left/Mine.class")); notSafe(nm, "own Java class file starts with the same bytes as a Mac program")
    }
    func testR5ChangeAfterScanIsSeenByLastCheck() throws {
        let nm = try proven(), r = rules(), s = try XCTUnwrap(r.recheck(nm)); XCTAssertEqual(s.tier, .safe); XCTAssertNil(r.objection(to: s))
        let i = nm + "/left/index.js", old = FS.info(i)!; try "0riginal".write(toFile: i, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(old.st_mtimespec.tv_sec))], ofItemAtPath: i)
        print("OBJECTION \(r.objection(to: s) ?? "none")"); XCTAssertNotNil(r.objection(to: s), "same size, same date edit after the scan")
    }
    func testR5CacheEntryDamaged() throws {
        let nm = try proven(), c = home + "/.npm/_cacache/content-v2/sha512"; let p = try XCTUnwrap(FileManager.default.subpathsOfDirectory(atPath: c).first { FS.isFile(c + "/" + $0) })
        var d = try Data(contentsOf: URL(fileURLWithPath: c + "/" + p)); d[d.count / 2] ^= 0xFF; try d.write(to: URL(fileURLWithPath: c + "/" + p)); let s = rules().recheck(nm); XCTAssertEqual(s?.tier, .review); XCTAssertEqual(s?.missingOriginals.count, 1)
    }
    // MARK: crates
    func crates() throws -> String {
        try put("cr/a-1.0.0/Cargo.toml", "x"); try put("cr/a-1.0.0/src/lib.rs", "orig"); let c = "home/.cargo/registry/cache/index.crates.io-0123456789abcdef/"; try put(c + "x"); try FileManager.default.removeItem(atPath: box + "/" + c + "x")
        XCTAssertTrue(Shell.run("/usr/bin/tar", ["-czf", box + "/" + c + "a-1.0.0.crate", "-C", box + "/cr", "a-1.0.0"]).ok)
        let s = "home/.cargo/registry/src/index.crates.io-0123456789abcdef"; try FileManager.default.createDirectory(atPath: box + "/" + s, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: box + "/cr/a-1.0.0", toPath: box + "/" + s + "/a-1.0.0"); try put(s + "/a-1.0.0/.cargo-ok", "{\"v\":1}"); return home + "/.cargo/registry/src"
    }
    func testR5CrateSources() throws {
        let c = try crates(), d = c + "/index.crates.io-0123456789abcdef/a-1.0.0"; isSafe(c)
        try "edit".write(toFile: d + "/src/lib.rs", atomically: false, encoding: .utf8); notSafe(c, "edited crate"); try "orig".write(toFile: d + "/src/lib.rs", atomically: false, encoding: .utf8); isSafe(c)
        try "mine".write(toFile: d + "/n.txt", atomically: false, encoding: .utf8); notSafe(c, "own file in crate")
        chmod(d + "/n.txt", 0); notSafe(c, "own file in crate that cannot be read"); chmod(d + "/n.txt", 0o644)
    }
    func testR5PipeDoesNotHang() throws {
        let c = try crates(), d = c + "/index.crates.io-0123456789abcdef/a-1.0.0"; mkfifo(d + "/pipe", 0o644); let nm = try proven(true); mkfifo(nm + "/left/pipe", 0o644)
        for (n, p, pipe) in [("crate", c, d + "/pipe"), ("npm", nm, nm + "/left/pipe")] {
            let done = DispatchSemaphore(value: 0), r = rules(); nonisolated(unsafe) var t: Tier?; DispatchQueue.global().async { t = r.recheck(p)?.tier; done.signal() }
            let hung = done.wait(timeout: .now() + 5) == .timedOut; print("PIPE \(n): hung \(hung) tier \(String(describing: t))"); XCTAssertFalse(hung, "\(n): the check waits forever on a named pipe")
            if hung { let fd = open(pipe, O_RDWR | O_NONBLOCK); for _ in 0..<50 where done.wait(timeout: .now() + 0.1) == .timedOut { }; close(fd); _ = done.wait(timeout: .now() + 5) }
        }
    }
    // MARK: archive reader
    static func header(_ name: String, _ size: [UInt8], _ type: Character) -> Data {
        var h = Data(count: 512); h.replaceSubrange(0..<name.utf8.count, with: Data(name.utf8)); h.replaceSubrange(124..<(124 + size.count), with: Data(size)); h[156] = type.asciiValue!; h.replaceSubrange(257..<262, with: Data("ustar".utf8)); return h
    }
    func gz(_ d: Data) throws -> Data { let p = box + "/odd.tar"; try d.write(to: URL(fileURLWithPath: p)); XCTAssertTrue(Shell.run("/usr/bin/gzip", ["-kf", p]).ok); return try Data(contentsOf: URL(fileURLWithPath: p + ".gz")) }
    static func pad(_ d: Data) -> Data { d + Data(count: (512 - d.count % 512) % 512) }
    func testR5ArchiveReaderOddButLegal() throws {
        XCTAssertNil(Originals.unpack(Data())); let good = try gz(Self.header("package/a", Array("00000000001 ".utf8), "0") + Self.pad(Data("x".utf8)) + Data(count: 1024))
        XCTAssertEqual(Originals.unpack(good)?.keys.sorted(), ["a"]); XCTAssertNil(Originals.unpack(good.prefix(good.count / 2))); XCTAssertNil(Originals.unpack(try gz(Self.header("package/a", Array("77777777777 ".utf8), "0"))))
        XCTAssertNil(Originals.unpack(try gz(Data("short".utf8)))); XCTAssertNil(Originals.unpack(try gz(Data(count: 2048))))
    }
    /// Each case would stop the program. A signal handler turns that into a quiet exit, so macOS writes no crash report. Run alone: VALIDATOR_TRAP=size|sum|short
    func testR5ArchiveReaderTraps() throws {
        guard let c = ProcessInfo.processInfo.environment["VALIDATOR_TRAP"] else { throw XCTSkip("run alone") }
        for s in [SIGTRAP, SIGILL, SIGSEGV, SIGABRT] { signal(s) { _ in _ = write(1, "TRAPPED\n", 8); _exit(42) } }
        let x: Data = switch c {
        case "size": Self.header("package/a", [0x80, 0, 0, 0, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF], "0")
        case "sum": Self.header("package/a", Array("00000000040 ".utf8), "x") + Self.pad(Data("9223372036854775807 path=aaaaaaa".utf8))
        default: Self.header("package/a", Array("00000000003 ".utf8), "x") + Self.pad(Data("1 x".utf8))
        }
        print("RESULT \(c): \(String(describing: Originals.unpack(try gz(x))))")
    }
    // MARK: round 4 gaps
    func testR5PutBackWhenRecordCannotBeWritten() throws {
        let (w, _) = try repo(), all = git(["rev-list", "--all"], w).out, r = try remover.trimGit(w, bytes: 0)
        chmod(support, 0o500); chmod(support + "/removed.lock", 0o400); defer { chmod(support, 0o700); chmod(support + "/removed.lock", 0o600) }
        do { try remover.putBack(r); print("PUTBACK no error") } catch { print("PUTBACK \(error.localizedDescription)") }
        XCTAssertEqual(git(["rev-list", "--all"], w).out, all, "the old history is not back"); print("PUTBACK left: \(FS.list(w).filter { $0.hasPrefix(".git") }), state \(remover.history.first?.state.rawValue ?? "-")")
        // The short history could not go to the Trash; it stays beside the project and the message says so.
        XCTAssertTrue(["", "?? .git.diskspacer-trimmed/\n"].contains(git(["status", "--porcelain"], w).out))
    }
    /// Starts to commit only once the new .git is being built, so commits fall as close to the swap as possible.
    func testR5CommitsLateInTrimSurvive() throws {
        var trimmed = 0, total = 0
        for round in 0..<12 {
            let (w, bare) = try repo(); nonisolated(unsafe) var made: [String] = [], stop = false; let l = NSLock(), g = DispatchGroup()
            DispatchQueue.global().async(group: g) {
                while !FS.exists(w + "/.git/diskspacer-new/shallow"), !l.withLock({ stop }) { usleep(200) }
                usleep(UInt32(round) * 12_000)
                while !l.withLock({ stop }) { if Git.run(["commit", "-q", "--allow-empty", "-m", "late"], in: w).ok { let c = Git.run(["rev-parse", "HEAD"], in: w).out.trimmingCharacters(in: .whitespacesAndNewlines); l.withLock { made.append(c) } } }
            }
            let r = try? remover.trimGit(w, bytes: 0); usleep(30_000); l.withLock { stop = true }; g.wait(); if r != nil { trimmed += 1 }; total += made.count
            for c in made where !c.isEmpty { XCTAssertTrue(Git.run(["cat-file", "-e", c], in: w).ok || r.map { Git.run(["--git-dir=" + $0.trashed, "cat-file", "-e", c], in: w).ok } ?? false, "commit lost, round \(round)") }
            XCTAssertTrue(Git.run(["fsck", "--connectivity-only"], in: w).ok); if let r { try remover.free(r) }
            try FileManager.default.removeItem(atPath: w); try FileManager.default.removeItem(atPath: bare)
        }
        print("LATE trimmed \(trimmed) of 12 rounds, \(total) commits, none lost unless reported")
    }
}
