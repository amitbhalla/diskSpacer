import Foundation

public enum Shell {
    public struct Output { public let status: Int32; public let out: String; public let err: String; public var ok: Bool { status == 0 } }

    /// Runs a tool directly (never through a shell), with a time limit.
    public static func run(_ tool: String, _ args: [String], cwd: String? = nil, env: [String: String] = [:], timeout: TimeInterval = 30) -> Output {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        var e = ProcessInfo.processInfo.environment
        e["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        e["LC_ALL"] = "en_US.UTF-8"
        for k in e.keys where k.hasPrefix("GIT_") { e[k] = nil }
        for (k, v) in env { e[k] = v }
        p.environment = e
        let o = Pipe(), r = Pipe()
        p.standardOutput = o; p.standardError = r; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return Output(status: -1, out: "", err: error.localizedDescription) }
        var od = Data(), rd = Data()
        let g = DispatchGroup()
        DispatchQueue.global().async(group: g) { od = o.fileHandleForReading.readDataToEndOfFile() }
        DispatchQueue.global().async(group: g) { rd = r.fileHandleForReading.readDataToEndOfFile() }
        let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        p.waitUntilExit()
        timer.cancel()
        g.wait()
        let status = p.terminationReason == .exit ? p.terminationStatus : -2
        return Output(status: status, out: String(decoding: od, as: UTF8.self), err: String(decoding: rd, as: UTF8.self))
    }
}

public enum FS {
    public static let home = Scanner.canonical(NSHomeDirectory())

    public static func info(_ path: String) -> stat? { var s = stat(); return lstat(path, &s) == 0 ? s : nil }
    public static func isRealDir(_ path: String) -> Bool { info(path).map { $0.st_mode & S_IFMT == S_IFDIR } ?? false }
    public static func isFile(_ path: String) -> Bool { info(path).map { $0.st_mode & S_IFMT == S_IFREG } ?? false }
    public static func exists(_ path: String) -> Bool { info(path) != nil }
    public static func list(_ path: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] }
    public static func text(_ path: String, limit: Int = 60_000_000) -> String? {
        guard let s = info(path), s.st_size <= limit else { return nil }
        return (try? Data(contentsOf: URL(fileURLWithPath: path))).map { String(decoding: $0, as: UTF8.self) }
    }
    public static func parent(_ p: String) -> String { (p as NSString).deletingLastPathComponent }
    public static func name(_ p: String) -> String { (p as NSString).lastPathComponent }
    public static func isInside(_ p: String, _ dir: String) -> Bool { p == dir || p.hasPrefix(dir == "/" ? "/" : dir + "/") }
    public static func tilde(_ p: String) -> String { isInside(p, home) ? "~" + p.dropFirst(home.count) : p }
}

public enum Fmt {
    public static func bytes(_ b: Int64) -> String {
        if b <= 0 { return "0 KB" }
        let units = ["KB", "MB", "GB", "TB"]
        var v = Double(b) / 1000, i = 0
        while v >= 999.5 && i < 3 { v /= 1000; i += 1 }
        let digits = i == 0 ? 0 : v < 10 ? 2 : v < 100 ? 1 : 0
        if i == 0 && v < 1 { return "1 KB" }
        return String(format: "%.\(digits)f\u{00A0}%@", v, units[i])
    }
    public static func count(_ n: Int) -> String { n.formatted(.number) }
}
