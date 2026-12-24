import Foundation
import CryptoKit
import os

/// Reads a virtual environment straight from disk, without running any Python inside it.
public struct PythonEnv {
    public struct Package {
        public let name: String, version: String
        public let requires: [(name: String, extras: Set<String>, onlyFor: String?)]
        /// Exact line for a requirements file, or nil if it cannot be reinstalled from anywhere.
        public let pin: String?
        public let localPath: String?
    }
    public enum Coverage {
        case locked(file: String, command: String), listed(file: String)
        case partial(file: String, missing: [String]), loose(file: String, names: [String]), unverified(file: String), none
    }

    public let path: String
    public let version: String
    public let packages: [Package]
    let siteDirs: [String]
    /// Installed packages without readable details, which therefore cannot be compared with any list.
    let nameless: [String]
    static let tools: Set<String> = ["pip", "setuptools", "wheel", "uv", "distribute", "pkg-resources"]
    static let generatedMark = "# Created by diskSpacer"
    static let verifiedMark = "# Checked:"

    public init?(path: String) {
        guard let cfg = FS.text(path + "/pyvenv.cfg"), FS.exists(path + "/bin/python") || FS.exists(path + "/bin/python3") else { return nil }
        self.path = path
        var v = ""
        for l in cfg.split(separator: "\n") {
            let kv = l.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2, ["version", "version_info"].contains(kv[0]) { v = kv[1] }
        }
        version = v
        siteDirs = FS.list(path + "/lib").filter { $0.hasPrefix("python") }.map { path + "/lib/" + $0 + "/site-packages" }.filter(FS.isRealDir)
        guard !siteDirs.isEmpty else { return nil }
        var out: [Package] = [], unknown: [String] = []
        for dir in siteDirs {
            for n in FS.list(dir) where n.hasSuffix(".dist-info") {
                guard let meta = FS.text(dir + "/" + n + "/METADATA") else { unknown.append(String(n.dropLast(10))); continue }
                out.append(Self.package(meta, direct: FS.text(dir + "/" + n + "/direct_url.json")))
            }
        }
        packages = out.sorted { $0.name < $1.name }
        nameless = unknown
    }

    public var versionShort: String { version.split(separator: ".").prefix(2).joined(separator: ".") }
    /// Packages no index can supply. The project's own code, installed in place, does not count.
    func localOnly(project: String) -> [String] {
        packages.filter { p in p.localPath.map { !(FS.isInside($0, project) && FS.isRealDir($0)) } ?? false }.map(\.name)
    }

    static func normalise(_ s: some StringProtocol) -> String { s.lowercased().replacing(/[-_.]+/, with: "-") }

    private static func package(_ meta: String, direct: String?) -> Package {
        var name = "", version = "", req: [(String, Set<String>, String?)] = []
        for l in meta.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) { // CRLF is one Character in Swift
            if l.isEmpty { break }
            if l.hasPrefix("Name: ") { name = String(l.dropFirst(6)) }
            else if l.hasPrefix("Version: ") { version = String(l.dropFirst(9)) }
            else if l.hasPrefix("Requires-Dist: "), let r = requirement(l.dropFirst(15)) {
                let extra = l.firstMatch(of: /extra\s*==\s*['"]([^'"]+)['"]/).map { normalise($0.output.1) }
                req.append((r.name, r.extras, extra))
            }
        }
        var pin: String? = "\(name)==\(version)", local: String?
        if let direct, let j = try? JSONSerialization.jsonObject(with: Data(direct.utf8)) as? [String: Any], let url = j["url"] as? String {
            if let vcs = j["vcs_info"] as? [String: Any], let kind = vcs["vcs"] as? String, let commit = vcs["commit_id"] as? String {
                let sub = (j["subdirectory"] as? String).map { "#subdirectory=\($0)" } ?? ""
                pin = "\(name) @ \(kind)+\(url)@\(commit)\(sub)"
                if url.hasPrefix("file:") { local = URL(string: url)?.path; pin = nil }
            } else if url.hasPrefix("file:") { local = URL(string: url)?.path ?? url; pin = nil }
            else { pin = "\(name) @ \(url)" }
        }
        return Package(name: name, version: version, requires: req.map { (name: $0.0, extras: $0.1, onlyFor: $0.2) }, pin: pin, localPath: local)
    }

    static func requirement(_ s: some StringProtocol) -> Wanted? {
        let str = String(s).trimmingCharacters(in: .whitespaces)
        guard let m = str.firstMatch(of: /^([A-Za-z0-9][A-Za-z0-9._-]*)\s*(?:\[([^\]]*)\])?\s*(.*)$/) else { return nil }
        let extras = Set((m.output.2 ?? "").split(separator: ",").map { normalise($0.trimmingCharacters(in: .whitespaces)) })
        let rest = m.output.3
        var exact: String?
        if rest.contains(";") { return Wanted(name: normalise(m.output.1), extras: extras, exact: nil) } // applies only on some systems or versions
        if rest.hasPrefix("=="), !rest.hasPrefix("===") {
            let v = rest.dropFirst(2).prefix { !";, #".contains($0) }
            if !v.contains("*"), !rest.prefix(while: { $0 != ";" }).contains(",") { exact = String(v).trimmingCharacters(in: .whitespaces) }
        } else if rest.hasPrefix("@") { exact = String(rest.dropFirst().prefix { $0 != ";" }).trimmingCharacters(in: .whitespaces) }
        return Wanted(name: normalise(m.output.1), extras: extras, exact: exact)
    }
    /// One line of a requirements file. `exact` is the pinned version or address, if there is one.
    struct Wanted { let name: String, extras: Set<String>, exact: String? }

    private static func same(_ a: String, _ b: String) -> Bool {
        func n(_ s: String) -> String { var v = s.lowercased(); while v.hasSuffix(".0") { v.removeLast(2) }; return v }
        return n(a) == n(b)
    }
    private static func isPublic(_ address: String) -> Bool {
        guard let u = URL(string: address), ["https", "git+https"].contains(u.scheme ?? ""), let h = u.host else { return false }
        return ["files.pythonhosted.org", "pypi.org", "github.com", "codeload.github.com"].contains(h)
    }
    /// The line would bring back exactly what is installed.
    private static func pins(_ w: Wanted, _ p: Package) -> Bool {
        guard let e = w.exact else { return false }
        if let pin = p.pin, let at = pin.range(of: " @ ") {
            let address = String(pin[at.upperBound...])
            return e == address && isPublic(address)
        }
        if p.version.contains("+") || e.contains("+") { return false } // private builds; the public index does not accept them
        return same(e, p.version)
    }

    /// Does the project have a record that recreates this environment?
    public func coverage(project: String) -> Coverage {
        let foreign = packages.filter { !Self.tools.contains(Self.normalise($0.name)) && !($0.localPath.map { FS.isInside($0, project) } ?? false) }
        if foreign.isEmpty { return .none }
        for (file, cmd) in [("uv.lock", "uv sync"), ("poetry.lock", "poetry install")] {
            guard let t = FS.text(project + "/" + file) else { continue }
            var have: [String: Set<String>] = [:], doubtful = Set<String>()
            for block in t.components(separatedBy: "[[package]]").dropFirst() {
                guard let n = block.firstMatch(of: /(?m)^name = "([^"]+)"/), let v = block.firstMatch(of: /(?m)^version = "([^"]+)"/) else { continue }
                have[Self.normalise(n.output.1), default: []].insert(String(v.output.1))
                let sure = file == "uv.lock" ? block.contains("source = { registry = \"https://pypi.org/simple") || block.contains("source = { git = \"https://github.com/") : !block.contains("[package.source]")
                if !sure { doubtful.insert(Self.normalise(n.output.1)) }
            }
            let missing = foreign.filter { p in !(have[Self.normalise(p.name)]?.contains { Self.same($0, p.version) } ?? false) }.map { Self.normalise($0.name) }
            let unsure = foreign.map { Self.normalise($0.name) }.filter(doubtful.contains)
            return !missing.isEmpty ? .partial(file: file, missing: missing) : unsure.isEmpty ? .locked(file: file, command: cmd) : .loose(file: file, names: unsure)
        }
        var best: Coverage = .none, bestMissing = Int.max
        let files = FS.list(project).filter { $0.hasPrefix("requirements") && $0.hasSuffix(".txt") }.sorted { a, b in
            a == "requirements.txt" ? true : b == "requirements.txt" ? false : a < b }
        for f in files {
            guard let list = Self.readList(project + "/" + f) else { continue }
            let missing = missingFrom(list, foreign)
            if missing.isEmpty {
                // Packages pulled in by others must be pinned too, and every pin must be the version that is installed.
                let loose = foreign.filter { p in !list.contains { $0.name == Self.normalise(p.name) && Self.pins($0, p) } }.map(\.name)
                if loose.isEmpty {
                    if let t = FS.text(project + "/" + f), t.hasPrefix(Self.generatedMark), !t.contains(Self.verifiedMark) { best = .unverified(file: f); bestMissing = 0; continue }
                    return .listed(file: f)
                }
                if bestMissing > 0 { best = .loose(file: f, names: loose); bestMissing = 0 }
                continue
            }
            if missing.count < bestMissing { best = .partial(file: f, missing: missing); bestMissing = missing.count }
        }
        return best
    }

    private static func readList(_ file: String, depth: Int = 0) -> [Wanted]? {
        guard depth < 5, let t = FS.text(file, limit: 5_000_000) else { return nil }
        var out: [Wanted] = []
        for raw in t.replacingOccurrences(of: "\\\n", with: " ").split(whereSeparator: \.isNewline) {
            var l = String(raw).trimmingCharacters(in: .whitespaces)
            if let c = l.range(of: " #") { l = String(l[..<c.lowerBound]) }
            if l.isEmpty || l.hasPrefix("#") { continue }
            if let m = l.firstMatch(of: /^(?:-r|--requirement)[ =]?\s*(.+)$/) {
                out += readList(FS.parent(file) + "/" + m.output.1, depth: depth + 1) ?? []
            } else if !l.hasPrefix("-"), let r = requirement(l) { out.append(r) }
        }
        return out
    }

    /// A package index or folder other than PyPI, named in the requirements files or pip's settings.
    func otherIndex(project: String, home: String) -> String? {
        // Requirements files can include others anywhere.
        var files = FS.list(project).filter { $0.hasPrefix("requirements") && $0.hasSuffix(".txt") }.map { project + "/" + $0 }, i = 0
        while i < files.count, i < 100 {
            for m in (FS.text(files[i]) ?? "").matches(of: /(?m)^\s*(?:-r|-c|--requirement|--constraint)[ =]?\s*(\S+)/) {
                let p = (FS.parent(files[i]) as NSString).appendingPathComponent(String(m.output.1))
                if !files.contains(p) { files.append(p) }
            }
            i += 1
        }
        let settings = [home + "/.config/pip/pip.conf", home + "/.pip/pip.conf", home + "/Library/Application Support/pip/pip.conf", path + "/pip.conf", home + "/.config/uv/uv.toml"]
        for f in files { if let t = FS.text(f), t.contains(/(?m)^\s*(-i|-f|--index-url|--extra-index-url|--find-links|--no-index)\b/) { return FS.name(f) } }
        for f in settings { if let t = FS.text(f), t.contains(/(?m)^\s*(\[?\[?index|index-url|extra-index-url|find-links|no-index)\b/) { return FS.tilde(f) } }
        return nil
    }

    /// Installed packages that neither the list nor any listed package's own dependencies explain.
    private func missingFrom(_ list: [Wanted], _ foreign: [Package]) -> [String] {
        let byName = Dictionary(packages.map { (Self.normalise($0.name), $0) }, uniquingKeysWith: { a, _ in a })
        var seen: [String: Set<String>] = [:]
        var stack = list.map { ($0.name, $0.extras) }
        while let (n, ex) = stack.popLast() {
            if let s = seen[n], ex.isSubset(of: s) { continue }
            let all = (seen[n] ?? []).union(ex)
            seen[n] = all
            for r in byName[n]?.requires ?? [] where r.onlyFor == nil || all.contains(r.onlyFor!) { stack.append((r.name, r.extras)) }
        }
        return foreign.map { Self.normalise($0.name) }.filter { seen[$0] == nil }
    }

    /// One line of a package's own list of installed files.
    private struct Recorded { let hash: String; let size: Int64?; let installed: Int }

    private func recorded() -> [String: Recorded] {
        var out: [String: Recorded] = [:]
        for d in siteDirs {
            for n in FS.list(d) where n.hasSuffix(".dist-info") {
                guard let t = FS.text(d + "/" + n + "/RECORD") else { continue }
                let settled = FS.info(d + "/" + n).map { Int($0.st_mtimespec.tv_sec) } ?? 0
                for l in t.split(whereSeparator: \.isNewline) {
                    // path,hash,size — a path that holds a comma or quote is wrapped in quotes.
                    var p = String(l.prefix { $0 != "," }), rest = l.dropFirst(p.count)
                    if l.hasPrefix("\""), let end = l.range(of: "\",") { p = l[l.index(after: l.startIndex)..<end.lowerBound].replacingOccurrences(of: "\"\"", with: "\""); rest = l[l.index(before: end.upperBound)...] }
                    let f = rest.split(separator: ",", omittingEmptySubsequences: false)
                    let full = p.hasPrefix("/") ? p : p.contains("..") ? ((d + "/" + p) as NSString).standardizingPath : d + "/" + p
                    out[full] = Recorded(hash: f.count > 1 ? String(f[1]) : "", size: f.count > 2 ? Int64(f[2]) : nil, installed: settled)
                }
            }
        }
        return out
    }

    private static func sha256(_ path: String) -> String? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
        return "sha256=" + Data(SHA256.hash(data: d)).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Compares every file with the lists the installer left behind.
    /// - Returns: the first file no package put there, and the first package file that is no longer as installed.
    func compare(_ f: Rules.Folder, everyByte: Bool) -> (stranger: String?, edited: String?) {
        let known = recorded(), own = f.path
        // The path the scan uses and the standardised one can differ in a leading /private.
        func find(_ p: String) -> Recorded? { known[p] ?? known[(p as NSString).standardizingPath] }
        let created = FS.info(own + "/pyvenv.cfg").map { Int($0.st_birthtimespec.tv_sec) } ?? 0
        var stranger: String?, suspects: [(String, Recorded)] = []
        f.walk { d, p in
            if stranger != nil { return false }
            let isCache = d.name == "__pycache__", sources = isCache ? Set(d.parent?.files.map(\.name) ?? []) : []
            for x in d.files where x.name != ".DS_Store" {
                let q = p + "/" + x.name
                if p == own { continue } // top level is checked by name in the rule
                if let r = find(q) {
                    if x.isSymlink || d.name.hasSuffix(".dist-info") && ["RECORD", "INSTALLER", "REQUESTED", "direct_url.json"].contains(x.name) { continue }
                    if let s = r.size, s != x.logical { suspects.append((q, Recorded(hash: "changed", size: nil, installed: 0))) }
                    else if everyByte && !r.hash.isEmpty || Int(x.mtime) > r.installed + 2 { suspects.append((q, r)) }
                    continue
                }
                if isCache, x.name.hasSuffix(".pyc"), let base = x.name.split(separator: ".").first, sources.contains(base + ".py") { continue }
                if p == own + "/bin" {
                    if Contents.matches(x.name, /(?:python|pythonw|𝜋thon|pypy)[\d.]*/) { continue }
                    if Contents.matches(x.name, /activate(?:\.(?:csh|fish|nu|ps1|bat|xsh))?|Activate\.ps1|activate_this\.py|deactivate\.bat|pydoc\.bat/) {
                        // People add their own settings to these.
                        if Int(x.mtime) > created + 60 { suspects.append((q, Recorded(hash: "", size: nil, installed: 0))) }
                        continue
                    }
                }
                if x.name == "_virtualenv.py" || x.name == "_virtualenv.pth" { continue }
                stranger = String(q.dropFirst(own.count + 1)); return false
            }
            return true
        }
        if stranger != nil { return (stranger, nil) }
        let bad = OSAllocatedUnfairLock<String?>(initialState: nil)
        let list = suspects
        DispatchQueue.concurrentPerform(iterations: list.count) { i in
            if bad.withLock({ $0 != nil }) { return }
            let (q, r) = list[i]
            if r.hash.isEmpty || autoreleasepool(invoking: { Self.sha256(q) }) != r.hash { bad.withLock { $0 = q } }
        }
        return (nil, bad.withLock { $0 }.map { String($0.dropFirst(own.count + 1)) })
    }

    // MARK: Writing a requirements file

    public struct WriteResult: Sendable {
        public let file: String
        public let packages: Int
        public let verified: Bool
        public let message: String
    }
    public struct WriteError: LocalizedError { let text: String; public var errorDescription: String? { text } }

    public func requirementsText(verified: String? = nil) -> String {
        var lines = ["\(Self.generatedMark) from \(FS.name(path)) (Python \(version)).",
                     "# Rebuild with: python\(versionShort) -m venv \(FS.name(path)) && \(FS.name(path))/bin/pip install -r <this file>"]
        if let verified { lines.append("\(Self.verifiedMark) \(verified)") }
        lines.append("")
        for p in packages where !Self.tools.contains(Self.normalise(p.name)) || p.pin?.contains(" @ ") == true {
            lines.append(p.pin ?? "# Local package, install by hand: \(p.name) from \(p.localPath ?? "unknown")")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Writes the exact installed versions next to the environment. Never overwrites a file you made.
    public func writeRequirements(project: String) throws -> WriteResult {
        let usable = packages.filter { $0.pin != nil && !Self.tools.contains(Self.normalise($0.name)) }
        guard !usable.isEmpty else { throw WriteError(text: "There are no installed packages to record.") }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("diskspacer-\(UUID().uuidString).txt").path
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        try requirementsText().write(toFile: tmp, atomically: true, encoding: .utf8)

        // Ask the package index whether every exact version can still be downloaded. Nothing is installed.
        var verified = false, note: String
        if let uv = ["/opt/homebrew/bin/uv", "/usr/local/bin/uv", FS.home + "/.local/bin/uv", FS.home + "/.cargo/bin/uv"].first(where: FS.exists) {
            let r = Shell.run(uv, ["pip", "compile", "--no-deps", "--no-header", "--no-config", "--quiet", "--python-version", versionShort, tmp], cwd: NSTemporaryDirectory(), timeout: 240)
            verified = r.ok
            note = r.ok ? "Every version can still be downloaded." : "Some versions could not be confirmed: " + (r.err.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init) ?? "no answer from the package index")
        } else {
            note = "uv is not installed, so diskSpacer could not check that every version can still be downloaded."
        }
        let day = Date().formatted(.iso8601.year().month().day())
        let text = requirementsText(verified: verified ? "all \(usable.count) versions were available for download on \(day)." : nil)
        var target: String?
        for n in ["requirements.txt", "requirements-exact.txt"] + (2...50).map({ "requirements-exact-\($0).txt" }) {
            let p = project + "/" + n
            // O_EXCL: creating fails rather than replacing an existing file.
            let fd = open(p, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            if fd >= 0 {
                let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                try h.write(contentsOf: Data(text.utf8)); try h.close()
                target = p; break
            }
            if errno != EEXIST { throw WriteError(text: "Could not write into \(FS.tilde(project)): \(String(cString: strerror(errno)))") }
            // Our own file may be refreshed, but only while nobody has changed a line in it.
            func body(_ t: String) -> [Substring] { t.split(whereSeparator: \.isNewline).filter { l in ![Self.generatedMark, "# Rebuild with:", Self.verifiedMark].contains { l.hasPrefix($0) } } }
            if let t = FS.text(p), t.hasPrefix(Self.generatedMark), body(t) == body(text) { try text.write(toFile: p, atomically: true, encoding: .utf8); target = p; break }
        }
        guard let target else { throw WriteError(text: "Could not find a free file name in \(FS.tilde(project)).") }
        return WriteResult(file: target, packages: usable.count, verified: verified, message: note)
    }
}
