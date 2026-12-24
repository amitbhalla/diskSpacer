import XCTest
import SwiftUI
@testable import diskSpacer
@testable import DiskCore

/// Independent validator: drives the app's own removal path on fixtures. No window; everything removed is put back.
@MainActor final class ValidatorRemovalTests: XCTestCase {
    var box = ""
    override func setUp() async throws {
        box = Scanner.canonical(NSTemporaryDirectory()) + "/dsval-app-" + UUID().uuidString
        setenv("DISKSPACER_SUPPORT", box + "-support", 1); try FileManager.default.createDirectory(atPath: box, withIntermediateDirectories: true)
    }
    override func tearDown() async throws {
        let r = Remover(); XCTAssertTrue(r.support.path.hasPrefix(box)); for x in r.history where x.state == .inTrash { try? r.free(x) }
        try? FileManager.default.removeItem(atPath: box); try? FileManager.default.removeItem(atPath: box + "-support")
    }
    func put(_ rel: String, _ text: String = "x", size: Int = 0) throws {
        let p = box + "/" + rel; try FileManager.default.createDirectory(atPath: FS.parent(p), withIntermediateDirectories: true)
        try (size > 0 ? Data(repeating: 7, count: size) : Data(text.utf8)).write(to: URL(fileURLWithPath: p))
    }
    func wait(_ what: String, _ ok: @escaping () -> Bool) async throws { for _ in 0..<300 { if ok() { return }; try await Task.sleep(for: .milliseconds(100)) }; XCTFail("timed out: \(what)") }
    func cargo() async throws -> (AppModel, Suggestion) {
        try put("rs/Cargo.toml", "[package]\nname='x'"); try put("rs/Cargo.lock", "version = 4"); try put("rs/src/main.rs", "fn main(){}"); try put("rs/target/CACHEDIR.TAG")
        for p in ["debug", "release"] { try put("rs/target/\(p)/.fingerprint/x-0123456789abcdef/lib-x"); try put("rs/target/\(p)/deps/x.rlib", size: p == "debug" ? 2_000_000 : 5_000_000) }
        let m = AppModel(); m.remembersFolders = false; m.scan(box); try await wait("scan") { !m.isScanning && !m.analysing && !m.suggestions.isEmpty }
        return (m, try XCTUnwrap(m.suggestions.first { $0.rule == "cargo" }))
    }
    func ready(_ m: AppModel, _ s: Suggestion) async throws -> Removal {
        m.picked = [s.id]; m.askToRemovePicked(); let r = try XCTUnwrap(m.removal); try await wait("check") { r.phase == .ready }; return r
    }
    /// A "your call" item made of two folders: the sheet must look into both and show the size of both.
    func testReviewItemWithTwoFoldersIsFullyAssessed() async throws {
        try put("rs/target/release/.env", "SECRET=1"); try put("rs/target/release/mine.sqlite", size: 1000)
        let (m, s) = try await cargo(); XCTAssertEqual(s.tier, .review); XCTAssertEqual(s.paths.count, 2)
        let i = try await ready(m, s).items[0]; print("SHEET bytes \(i.bytes) of \(s.alloc); warnings: \(i.warnings)")
        XCTAssertGreaterThanOrEqual(i.bytes, s.alloc, "size shown leaves out the second folder")
        XCTAssertTrue(i.warnings.contains { $0.contains(".env file") }, ".env in the second folder is not mentioned"); XCTAssertTrue(i.warnings.contains { $0.contains("database") }, "database in the second folder is not mentioned")
    }
    func testSafeItemChangedWhileSheetIsOpenStays() async throws {
        let (m, s) = try await cargo(); XCTAssertEqual(s.tier, .safe); let r = try await ready(m, s)
        try put("rs/target/release/thesis.docx", "mine"); m.runRemoval(r); try await wait("run") { r.phase == .finished }
        print("SKIP \(r.items[0].status)"); XCTAssertTrue(r.removed.isEmpty); XCTAssertTrue(FS.exists(box + "/rs/target/release/thesis.docx")); XCTAssertTrue(FS.exists(box + "/rs/target/debug"))
    }
    func testRemoveAndPutBackBothFolders() async throws {
        let (m, s) = try await cargo(), r = try await ready(m, s); m.runRemoval(r); try await wait("run") { r.phase == .finished }
        XCTAssertEqual(r.items[0].status, .done); XCTAssertEqual(r.removed.count, 2); XCTAssertFalse(FS.exists(box + "/rs/target/debug")); XCTAssertTrue(FS.exists(box + "/rs/target/CACHEDIR.TAG"))
        m.putBack(r.removed, for: r); try await wait("back") { r.message != nil }
        for p in ["debug", "release"] { XCTAssertTrue(FS.exists(box + "/rs/target/\(p)/deps/x.rlib")) }
    }
    func testManualItemReplacedWhileSheetIsOpenStays() async throws {
        try put("a/old/x.bin", size: 2_000_000); let m = AppModel(); m.remembersFolders = false; m.scan(box); try await wait("scan") { !m.isScanning && !m.analysing }
        m.askToRemove(paths: [box + "/a/old"]); let r = try XCTUnwrap(m.removal); try await wait("check") { r.phase == .ready }
        try FileManager.default.moveItem(atPath: box + "/a/old", toPath: box + "/a/kept"); try put("a/old/new-work.txt", "mine"); r.acknowledged = true
        m.runRemoval(r); try await wait("run") { r.phase == .finished }; print("SKIP \(r.items[0].status)"); XCTAssertTrue(FS.exists(box + "/a/old/new-work.txt")); XCTAssertTrue(r.removed.isEmpty)
    }
    /// Draws the clean-up screen and the removal sheet in memory. VALIDATOR_PNG=<folder> also saves the pictures.
    func testR5CompareButtonAndSheetAreDrawn() async throws {
        let e = "\"node_modules/left\":{\"version\":\"1.0.0\",\"resolved\":\"https://registry.npmjs.org/left/-/left-1.0.0.tgz\",\"integrity\":\"sha512-\(Data(repeating: 9, count: 64).base64EncodedString())\"}"
        try put("web/package.json", #"{"name":"web","dependencies":{"left":"1.0.0"}}"#); try put("web/package-lock.json", "{\"packages\":{\"\":{\"dependencies\":{\"left\":\"1.0.0\"}},\(e)}}")
        try put("web/node_modules/left/index.js", size: 3_000_000); try put("web/node_modules/.package-lock.json", "{\"packages\":{\(e)}}"); try put("rs/target/release/.env", "SECRET=1")
        let (m, c) = try await cargo(), s = try XCTUnwrap(m.suggestions.first { $0.rule == "node" }); XCTAssertEqual(s.missingOriginals.count, 1); m.screen = .cleanup; m.focused = s.id
        func save(_ v: some View, _ w: CGFloat, _ h: CGFloat, _ n: String) throws {
            let host = NSHostingView(rootView: v.environment(m).environment(\.colorScheme, .light).background(.white)); host.frame = CGRect(x: 0, y: 0, width: w, height: h); host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: rep)
            if let d = ProcessInfo.processInfo.environment["VALIDATOR_PNG"] { try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: d + "/" + n)) }
        }
        try save(CleanupView(), 1200, 800, "cleanup.png")
        m.compareOriginals([s]); XCTAssertEqual(m.comparing, [s.id]); try await wait("compare") { m.notice != nil }; print("NOTICE \(m.notice!.title): \(m.notice!.text)"); XCTAssertTrue(m.comparing.isEmpty)
        let r = try await ready(m, c); try save(RemovalSheet(removal: r), 620, 520, "sheet.png")
    }
}
