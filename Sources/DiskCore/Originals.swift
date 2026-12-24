import Foundation
import CryptoKit
import zlib

/// A published package archive: its checksum and where it can be downloaded again.
public struct Original: Sendable, Hashable { public let integrity: String; public let url: String }

/// Lists of the files inside published packages, with a checksum for each file.
/// They come from the download caches of npm and cargo, or from the npm registry when the person asks for it.
public final class Originals: @unchecked Sendable {
    public static let shared = Originals()
    /// Path inside the package → SHA-256 of the file.
    public typealias Files = [String: Data]

    private let lock = NSLock()
    private var known: [String: Files] = [:]
    private var fetched: [String: Files] = [:]
    private let file: URL

    public init(support: URL = Remover.supportFolder) {
        file = support.appendingPathComponent("originals.json")
        if let d = try? Data(contentsOf: file), let f = try? JSONDecoder().decode([String: Files].self, from: d) { fetched = f; known = f }
    }

    func remember(_ key: String, _ files: Files) { lock.withLock { known[key] = files } }
    private func recall(_ key: String) -> Files? { lock.withLock { known[key] } }

    /// The files of an npm package, if npm still has its archive or it was downloaded before.
    func npm(_ integrity: String, home: String) -> Files? {
        if let f = recall(integrity) { return f }
        for part in integrity.split(separator: " ") {
            let p = part.split(separator: "-", maxSplits: 1)
            guard p.count == 2, let raw = Data(base64Encoded: String(p[1])), raw.count >= 20 else { continue }
            let hex = raw.map { String(format: "%02x", $0) }.joined()
            let path = home + "/.npm/_cacache/content-v2/\(p[0])/\(hex.prefix(2))/\(hex.dropFirst(2).prefix(2))/\(hex.dropFirst(4))"
            // The archive has to match its own checksum before it counts as an original.
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)), Self.fits(d, integrity), let f = Self.unpack(d) else { continue }
            remember(integrity, f)
            return f
        }
        return nil
    }

    /// The files of a crate, from cargo's own download.
    func crate(_ path: String) -> Files? {
        if let f = recall(path) { return f }
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)), let f = Self.unpack(d) else { return nil }
        remember(path, f)
        return f
    }

    static func fits(_ d: Data, _ integrity: String) -> Bool {
        for part in integrity.split(separator: " ") {
            if part.hasPrefix("sha512-") { return Data(SHA512.hash(data: d)).base64EncodedString() == part.dropFirst(7) }
        }
        return integrity.hasPrefix("sha1-") && Data(Insecure.SHA1.hash(data: d)).base64EncodedString() == integrity.dropFirst(5)
    }

    /// Downloads archives from the npm registry, compares each with its checksum and keeps only the list of its files.
    /// - Returns: how many could not be had.
    public func fetch(_ wanted: [Original], progress: @escaping @Sendable (Int) -> Void = { _ in }) async -> Int {
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 20
        let net = URLSession(configuration: setup)
        defer { net.finishTasksAndInvalidate() }
        let list = Array(Set(wanted)).filter { recall($0.integrity) == nil }
        var next = 0, done = 0, failed = 0
        await withTaskGroup(of: (Original, Files?).self) { group in
            func add() {
                guard next < list.count, !Task.isCancelled else { return }
                let o = list[next]; next += 1
                group.addTask {
                    guard let u = URL(string: o.url), u.scheme == "https", ["registry.npmjs.org", "registry.yarnpkg.com"].contains(u.host ?? ""),
                          let (d, r) = try? await net.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200, Self.fits(d, o.integrity) else { return (o, nil) }
                    return (o, Self.unpack(d))
                }
            }
            for _ in 0..<8 { add() }
            for await (o, f) in group {
                if let f { lock.withLock { known[o.integrity] = f; fetched[o.integrity] = f } } else { failed += 1 }
                done += 1; progress(done); add()
            }
        }
        let all = lock.withLock { fetched }
        if let d = try? JSONEncoder().encode(all) { try? d.write(to: file, options: .atomic) }
        return failed
    }

    // MARK: Reading archives

    /// Reads a .tgz in memory. The first folder of every path is dropped, as npm and cargo do. Nil if anything looks wrong.
    static func unpack(_ gz: Data) -> Files? {
        var z = z_stream()
        guard inflateInit2_(&z, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&z) }
        var tar = Data(), chunk = [UInt8](repeating: 0, count: 1 << 18), end = false
        let good: Bool = gz.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            z.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress)
            z.avail_in = uInt(raw.count)
            while !end {
                let room = chunk.count
                let code = chunk.withUnsafeMutableBufferPointer { b -> Int32 in z.next_out = b.baseAddress; z.avail_out = uInt(room); return inflate(&z, Z_NO_FLUSH) }
                tar.append(contentsOf: chunk[0..<(room - Int(z.avail_out))])
                if code == Z_STREAM_END { end = true } else if code != Z_OK { return false }
                if tar.count > 2_000_000_000 { return false }
            }
            return true
        }
        guard good else { return nil }
        var out: Files = [:], at = 0, long: String?
        func text(_ from: Int, _ n: Int) -> String { String(decoding: tar[from..<(from + n)].prefix { $0 != 0 }, as: UTF8.self) }
        while at + 512 <= tar.count {
            if tar[at] == 0 { break }
            let field = tar[(at + 124)..<(at + 136)]
            let size: Int
            if field.first! & 0x80 != 0 { size = field.dropFirst(6).reduce(0) { $0 << 8 | Int($1) } } // 48 bits, cannot overflow
            else { guard let n = Int(text(at + 124, 12).trimmingCharacters(in: .whitespaces), radix: 8) else { return nil }; size = n }
            let body = at + 512
            guard size >= 0, size <= tar.count - body else { return nil }
            let prefix = text(at + 257, 5) == "ustar" ? text(at + 345, 155) : ""
            var name = long ?? (prefix.isEmpty ? "" : prefix + "/") + text(at, 100)
            switch tar[at + 156] {
            case UInt8(ascii: "x"): // extended header: "<length> path=<name>\n"
                var p = body
                while p < body + size, let sp = tar[p..<(body + size)].firstIndex(of: 32), let n = Int(String(decoding: tar[p..<sp], as: UTF8.self)), n > 0, n <= body + size - p, sp + 1 <= p + n - 1 {
                    let l = String(decoding: tar[(sp + 1)..<(p + n - 1)], as: UTF8.self)
                    if l.hasPrefix("path=") { long = String(l.dropFirst(5)) }
                    p += n
                }
            case UInt8(ascii: "L"): long = text(body, size)
            case 0, UInt8(ascii: "0"):
                long = nil
                if name.hasPrefix("./") { name.removeFirst(2) }
                if let s = name.firstIndex(of: "/") { out[String(name[name.index(after: s)...])] = Data(SHA256.hash(data: tar[body..<(body + size)])) }
            case UInt8(ascii: "g"): break
            default: long = nil
            }
            at = body + (size + 511) / 512 * 512
        }
        return out.isEmpty ? nil : out
    }

    /// Nil for anything that is not a readable, regular file. Opening a named pipe would wait forever.
    static func sha256(_ path: String) -> Data? {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, let d = try? h.readToEnd() ?? Data() else { return nil }
        return Data(SHA256.hash(data: d))
    }
}

extension Contents {
    struct Proof { var different: String?; var missing: [Original] = []; var unknown: String?; var packages = 0 }

    /// Compares every file of every npm package in the folder with the archive it was installed from.
    static func npmProof(_ f: Folder, have: [String: Any], key: String, home: String, store: Originals = .shared) -> Proof {
        struct Job { let files: [(FileEntry, String)]; let base: String; let integrity: String }
        var proof = Proof(), jobs: [Job] = [], recorded = Set<String>(), programs = Set<Data>()
        func entry(_ k: String) -> [String: Any] { have[k] as? [String: Any] ?? [:] }
        /// Every regular file below a folder, except in packages that npm recorded: those are looked at on their own.
        func own(_ node: DirNode, _ path: String) -> [(FileEntry, String)] {
            var files: [(FileEntry, String)] = [], stack = [(node, path)]
            f.tree.locked {
                while let (d, p) = stack.popLast() {
                    for x in d.files where !x.isSymlink && x.name != ".DS_Store" { files.append((x, p + "/" + x.name)) }
                    for c in d.dirs where !recorded.contains(p + "/" + c.name) { stack.append((c, p + "/" + c.name)) }
                }
            }
            return files
        }
        for k in have.keys where k.hasPrefix(key + "/") && entry(k)["link"] as? Bool != true { recorded.insert(f.path + k.dropFirst(key.count)) }
        // Nothing may lie outside the packages: not in .bin, not in a build tool's folder, not under any hidden name.
        if let x = own(f.node, f.path).first(where: { $0.1 != f.path + "/.package-lock.json" }) { proof.different = String(x.1.dropFirst(f.path.count + 1)); return proof }
        for k in have.keys.sorted() where k.hasPrefix(key + "/") {
            let e = entry(k), path = f.path + k.dropFirst(key.count)
            if e["link"] as? Bool == true { continue }
            guard let node = f.tree.locked({ f.tree.node(at: path) }) else { continue } // optional, not installed on this Mac
            // A bundled package came inside the archive of the package that contains it.
            var owner = k
            while entry(owner)["inBundle"] as? Bool == true, let r = owner.range(of: "/node_modules/", options: .backwards) { owner = String(owner[..<r.lowerBound]) }
            let o = entry(owner)
            guard let integrity = o["integrity"] as? String else { proof.unknown = proof.unknown ?? FS.name(k); continue }
            proof.packages += 1
            if store.npm(integrity, home: home) == nil {
                if let u = o["resolved"] as? String { proof.missing.append(Original(integrity: integrity, url: u)) } else { proof.unknown = proof.unknown ?? FS.name(k) }
                continue
            }
            jobs.append(Job(files: own(node, path), base: f.path + owner.dropFirst(key.count) + "/", integrity: integrity))
        }
        guard proof.missing.isEmpty, proof.unknown == nil else { return proof }
        // An installer may copy a program from one package into another (esbuild does). It is still a published file.
        for j in jobs { if let w = store.npm(j.integrity, home: home) { for (n, h) in w where n.hasPrefix("bin/") { programs.insert(h) } } }
        let hit = NSLock(), list = jobs, published = programs
        nonisolated(unsafe) var bad: String?
        DispatchQueue.concurrentPerform(iterations: list.count) { i in
            if hit.withLock({ bad != nil }) { return }
            let j = list[i]
            guard let want = store.npm(j.integrity, home: home) else { return hit.withLock { bad = j.base } }
            for (_, p) in j.files {
                let rel = String(p.dropFirst(j.base.count))
                let ok = autoreleasepool { () -> Bool in
                    // npm renames .gitignore to .npmignore while unpacking.
                    let w = want[rel] ?? (FS.name(rel) == ".npmignore" ? want[String(rel.dropLast(10)) + ".gitignore"] : nil)
                    guard let h = Originals.sha256(p) else { return false }
                    return w == h || w != nil && rel.hasPrefix("bin/") && published.contains(h)
                }
                if !ok { hit.withLock { bad = bad ?? p }; return }
            }
        }
        proof.different = bad.map { String($0.dropFirst(f.path.count + 1)) }
        return proof
    }

    /// Compares unpacked crates with cargo's downloads. Returns the first file that differs.
    static func crateDifference(_ f: Folder, store: Originals = .shared) -> String? {
        for index in f.tree.locked({ f.node.dirs }) {
            let downloads = FS.parent(f.path) + "/cache/" + index.name + "/"
            let crates = f.tree.locked { index.dirs }
            let lock = NSLock()
            nonisolated(unsafe) var bad: String?
            DispatchQueue.concurrentPerform(iterations: crates.count) { i in
                if lock.withLock({ bad != nil }) { return }
                let base = f.path + "/" + index.name + "/" + crates[i].name
                guard let want = store.crate(downloads + crates[i].name + ".crate") else { return lock.withLock { bad = crates[i].name } }
                var files: [String] = []
                Folder(tree: f.tree, node: crates[i], path: base).walk { d, p in files += d.files.filter { !$0.isSymlink && $0.name != ".DS_Store" }.map { p + "/" + $0.name }; return true }
                for p in files where p != base + "/.cargo-ok" {
                    if !autoreleasepool(invoking: { Originals.sha256(p).map { $0 == want[String(p.dropFirst(base.count + 1))] } ?? false }) { return lock.withLock { bad = String(p.dropFirst(f.path.count + 1)) } }
                }
            }
            if let bad { return bad }
        }
        return nil
    }
}
