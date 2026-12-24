import XCTest
import SwiftUI
@testable import diskSpacer
@testable import DiskCore

/// Lays out and draws the real views in memory. No window appears.
@MainActor final class RenderTests: XCTestCase {
    var box = ""
    override func setUp() async throws {
        box = Scanner.canonical(NSTemporaryDirectory()) + "/dsapp-" + UUID().uuidString
        setenv("DISKSPACER_SUPPORT", box + "/support", 1)
        try FileManager.default.createDirectory(atPath: box, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(atPath: box) }

    func draw(_ v: some View, _ w: CGFloat, _ h: CGFloat) -> NSBitmapImageRep? {
        let host = NSHostingView(rootView: v)
        host.frame = CGRect(x: 0, y: 0, width: w, height: h)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    func testLegendWithEveryNumberOfKinds() {
        for n in 0...Kind.allCases.count {
            let m = AppModel()
            for k in Kind.allCases.prefix(n) { m.folder.kinds[Int(k.rawValue)] = Int64(k.rawValue + 1) * 1_000_000_000 }
            for clear in [Int64(0), 5_000_000_000] { m.folder.clearable = clear
                for w in [80, 300, 620, 980, 2400] as [CGFloat] { XCTAssertNotNil(draw(Legend().environment(m), w, 30), "\(n) kinds, width \(w)") }
            }
        }
    }

    func testEveryScreenWithAndWithoutContent() async throws {
        let ext = ["mp4", "mp3", "jpg", "pdf", "swift", "zip", "sqlite", "dmg", "log"]
        for n in [0, 1, 3, 4, 5, 6, 8, 9] {
            let dir = box + "/k\(n)"
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for e in ext.prefix(n) { try Data(count: 1_500_000).write(to: URL(fileURLWithPath: dir + "/a long name that has to be cut somewhere \(e).\(e)")) }
            let m = AppModel(); m.remembersFolders = false
            m.scan(dir)
            for _ in 0..<100 where m.isScanning || m.folder.files < n { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertEqual(m.folder.files, n)
            for s in Screen.allCases { m.screen = s; m.touch(); try await Task.sleep(for: .milliseconds(120))
                for scheme in [ColorScheme.light, .dark] { XCTAssertNotNil(draw(MainView().environment(m).environment(\.colorScheme, scheme), 1280, 840), "\(n) \(s)") }
            }
        }
    }
}
