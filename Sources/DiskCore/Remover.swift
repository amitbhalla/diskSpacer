import Foundation

/// Hard limits. These hold for every deletion, no matter what asked for it.
public enum Guardrail {
    public static func blockReason(_ path: String, home: String = FS.home) -> String? {
        guard path.hasPrefix("/"), !path.contains("/../"), !path.hasSuffix("/.."), !path.contains("/./") else { return "This is not a full path." }
        let real = FileTree.join(Scanner.canonical(FS.parent(path)), FS.name(path))
        guard let st = FS.info(real) else { return "It no longer exists." }
        // The disk ignores upper and lower case, so the comparison must too.
        let p = real.lowercased(), h = home.lowercased()
        func inside(_ d: String) -> Bool { FS.isInside(p, d.lowercased()) }
        func holds(_ d: String) -> Bool { FS.isInside(d.lowercased(), p) }

        if holds(h) { return "This contains your whole home folder." }
        if inside(h) {
            let rel = String(p.dropFirst(h.count + 1))
            let parts = rel.split(separator: "/")
            if parts.count == 1, ["library", "documents", "desktop", "downloads", "movies", "music", "pictures", "public", "applications", ".trash", ".config", ".local", ".cache"].contains(rel) {
                return "macOS or your tools need this folder. Open it and remove things inside instead."
            }
            for d in [".ssh", ".gnupg", "library/keychains", "library/mobile documents", "library/mail", "library/messages", "library/application support/diskspacer", "library/application support/addressbook", "library/calendars"] where FS.isInside(rel, d) || FS.isInside(d, rel) {
                return "This holds keys, messages or synced data that must not be removed here."
            }
            if parts.first == ".trash" { return "This is already in the Trash." }
            if parts.count == 2, parts[0] == "library", !["caches"].contains(String(parts[1])) || true { return "This is a core folder of your Mac account. Open it and remove things inside instead." }
        } else if inside("/Applications") {
            if p == "/applications" || inside("/Applications/Utilities") { return "macOS needs this folder." }
            if inside("/Applications/diskSpacer.app") { return "This is diskSpacer itself." }
        } else if p.hasPrefix("/volumes/") {
            if p.split(separator: "/").count <= 2 { return "This is a whole disk." }
        } else if inside("/Users/Shared") {
            if p == "/users/shared" { return "macOS needs this folder." }
        } else if !(p.hasPrefix("/private/tmp/") || p.hasPrefix("/private/var/folders/")) {
            return "This belongs to macOS or another user."
        }
        // Libraries that macOS apps keep as a folder; single pieces must not be pulled out.
        if p.contains(".photoslibrary/") || p.contains(".musiclibrary/") || p.contains(".tvlibrary/") { return "This is part of a media library. Remove things in the app it belongs to." }
        if inside(home + "/Pictures/Photos Library.photoslibrary") { return "This is your photo library." }
        for d in ["Containers", "Group Containers", "Application Support", "Application Scripts"] where inside(home + "/Library/" + d) {
            let first = p.dropFirst((h + "/library/" + d.lowercased() + "/").count).prefix { $0 != "/" }
            if first.hasPrefix("com.apple.") || first.hasPrefix("group.com.apple.") { return "This is the data of a macOS app, such as Notes or Safari." }
        }
        if inside(home + "/Library/Accounts") || inside(home + "/Library/Cookies") || inside(home + "/Library/Safari") { return "This holds your accounts or browser data." }
        var parentStat = stat()
        if lstat(FS.parent(real), &parentStat) == 0, parentStat.st_dev != st.st_dev { return "This is a whole disk." }
        if let app = Bundle.main.bundlePath.nonEmpty, app.hasSuffix(".app"), FS.isInside(app.lowercased(), p) { return "This contains diskSpacer itself." }
        return nil
    }
}

/// What a person should know before removing something the rules did not vouch for.
public struct Assessment: Sendable {
    public var blocked: String?
    public var warnings: [String] = []
    public var notes: [String] = []
    public init() {}
}

public enum Assessor {
    public static func assess(_ path: String, tree: FileTree?, inUse: InUse, refs: References, home: String = FS.home) -> Assessment {
        var a = Assessment()
        a.blocked = Guardrail.blockReason(path, home: home)
        if a.blocked != nil { return a }
        if let who = inUse.user(of: path, project: nil) { a.warnings.append("\(who) has files open in here right now.") }
        else if !inUse.reliable { a.warnings.append("Could not check whether a program is using this.") }
        if let who = refs.dependant(on: path, project: nil) { a.warnings.append("Something on this Mac runs from here: \(who).") }
        if FS.isInside(path, home + "/Library") && !FS.isInside(path, home + "/Library/Caches") { a.warnings.append("Apps keep their settings and data in Library. Removing this may reset an app.") }
        if FS.name(path) == ".git" { a.warnings.append("This is the complete version history of “\(FS.name(FS.parent(path)))”. Every older version saved only on this Mac would be gone.") }

        // Part of a project: say what git does not have a copy of.
        if FS.name(path) != ".git", let repo = Git.repo(above: FS.parent(path)) {
            let r = Git.run(["status", "--porcelain", "-z", "--untracked-files=all", "--", path], in: repo, timeout: 60)
            let n = r.out.split(separator: "\0").count
            if !r.ok { a.warnings.append("Git could not say whether this is saved in “\(FS.name(repo))”.") }
            else if n > 0 { a.warnings.append("\(n) file\(n == 1 ? "" : "s") in here \(n == 1 ? "is" : "are") new or changed and not committed to “\(FS.name(repo))”.") }
            else if Git.run(["check-ignore", "-q", path], in: repo).ok { a.notes.append("The project “\(FS.name(repo))” leaves this out of git, so git has no copy of it.") }
        }

        var repos: [String] = [], env = 0, media: [Kind: Int] = [:], dbs = 0
        if let tree {
            tree.locked {
                guard let n = tree.node(at: path) else { return }
                var stack = [(n, path)]
                while let (d, p) = stack.popLast() {
                    // Downloaded and built files are full of pictures and documents, so those are not worth counting there.
                    let generated = d.name == "node_modules" || d.name == "site-packages" || d.context == .dependency || d.context == .build
                    if d.name == ".git" { if d !== n { repos.append(FS.parent(p)) }; continue }
                    for f in d.files {
                        if f.name == ".git" { repos.append(p) }
                        if f.name == ".env" || (f.name.hasPrefix(".env.") && !f.name.hasSuffix("example") && !f.name.hasSuffix("sample")) { env += 1 }
                        if !generated, f.kind == .image || f.kind == .video || f.kind == .document { media[f.kind, default: 0] += 1 }
                        if ["db", "sqlite", "sqlite3"].contains((f.name as NSString).pathExtension) { dbs += 1 }
                    }
                    for c in d.dirs { stack.append((c, p + "/" + c.name)) }
                }
            }
        }
        var clean = 0
        for r in repos.prefix(40) {
            let s = Git.status(r)
            let n = "“\(FS.name(r))”"
            if !s.readable { a.warnings.append("Git could not read \(n), so unsaved work there is unknown.") }
            else if s.fullyPushed { clean += 1 }
            else {
                var why: [String] = []
                if s.uncommitted > 0 { why.append("\(s.uncommitted) changed file\(s.uncommitted == 1 ? "" : "s") not committed") }
                if !s.hasRemote { why.append("no online copy") } else if s.unpushed > 0 { why.append("\(s.unpushed) commit\(s.unpushed == 1 ? "" : "s") not pushed") }
                if s.stashes > 0 { why.append("\(s.stashes) stash\(s.stashes == 1 ? "" : "es")") }
                a.warnings.append("The project \(n) has work that exists only on this Mac: \(why.joined(separator: ", ")).")
            }
        }
        if repos.count > 40 { a.warnings.append("\(repos.count - 40) more git projects inside were not checked.") }
        if clean > 0 { a.notes.append(clean == 1 ? "Its git project is fully pushed online." : "\(clean) git projects inside are fully pushed online.") }
        if env > 0 { a.warnings.append("Contains \(env) .env file\(env == 1 ? "" : "s"). Passwords and keys in there are usually not saved anywhere else.") }
        if dbs > 0 { a.warnings.append("Contains \(dbs) database file\(dbs == 1 ? "" : "s").") }
        let m = [Kind.document, .image, .video].compactMap { k in media[k].map { "\(Fmt.count($0)) \(k.title.lowercased())" } }
        if !m.isEmpty { a.notes.append("Contains " + m.joined(separator: ", ") + ".") }
        return a
    }
}

public struct Removed: Codable, Identifiable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case inTrash, putBack, freed, missing }
    public var id = UUID()
    public var original: String
    public var trashed: String
    public var inode: UInt64
    public var device: Int32
    public var bytes: Int64
    public var reclaim: Int64
    public var date: Date
    public var label: String
    public var restore: String?
    public var state: State = .inTrash
    public var isTrimmedGit = false
}

/// Moves things to the Trash and remembers where they went. Only ever erases what it put there itself.
public final class Remover: @unchecked Sendable {
    public struct Failure: LocalizedError { let text: String; public init(text: String) { self.text = text }; public var errorDescription: String? { text } }
    private let lock = NSLock()
    private let file: URL
    public let support: URL
    private var items: [Removed] = []

    public static var supportFolder: URL {
        ProcessInfo.processInfo.environment["DISKSPACER_SUPPORT"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("diskSpacer")
    }

    public init(support: URL? = nil) {
        let dir = support ?? Self.supportFolder
        self.support = dir
        file = dir.appendingPathComponent("removed.json")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        lock.withLock { reload() }
    }

    public var history: [Removed] { lock.withLock { items } }

    /// The file is the truth, because the app and the command-line tool may both be running.
    private func reload() {
        guard let d = try? Data(contentsOf: file) else { return }
        if let l = try? JSONDecoder().decode([Removed].self, from: d) { items = l }
        else { try? FileManager.default.moveItem(at: file, to: support.appendingPathComponent("removed-unreadable-\(Int(Date().timeIntervalSince1970)).json")) }
    }
    /// Reads, changes and writes the list while no other process can.
    private func change(_ body: (inout [Removed]) -> Void) throws {
        try lock.withLock {
            let fd = open(support.appendingPathComponent("removed.lock").path, O_RDWR | O_CREAT, 0o600)
            guard fd >= 0 else { throw Failure(text: "Could not open diskSpacer’s own record of removed items.") }
            defer { close(fd) }
            guard flock(fd, LOCK_EX) == 0 else { throw Failure(text: "Could not lock diskSpacer’s own record of removed items.") }
            reload()
            body(&items)
            try JSONEncoder().encode(items).write(to: file, options: .atomic)
        }
    }
    private func update(_ id: UUID, _ s: Removed.State) { try? change { l in if let i = l.firstIndex(where: { $0.id == id }) { l[i].state = s } } }

    public struct Identity: Sendable, Equatable { public let inode: UInt64; public let device: Int32 }
    public static func identity(_ path: String) -> Identity? { FS.info(path).map { Identity(inode: UInt64($0.st_ino), device: $0.st_dev) } }

    /// - Parameter expected: identity seen when the person confirmed. A different object at the same path is refused.
    @discardableResult
    public func trash(_ path: String, expected: Identity? = nil, bytes: Int64, reclaim: Int64, label: String, restore: String? = nil, home: String = FS.home) throws -> Removed {
        if let b = Guardrail.blockReason(path, home: home) { throw Failure(text: b) }
        guard let id = Self.identity(path) else { throw Failure(text: "It no longer exists.") }
        if let expected, expected != id { throw Failure(text: "It was replaced by something else since you looked. Scan again.") }
        // Nothing moves unless the way back can be written down.
        do { try change { _ in } } catch { throw Failure(text: "diskSpacer cannot write its record of removed items, so nothing was moved. \(error.localizedDescription)") }
        if FS.name(path) == ".venv" || FS.isFile(path + "/pyvenv.cfg") { saveReceipt(path) }
        var result: NSURL?
        do { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result) }
        catch { throw Self.explain(error as NSError, path) }
        guard let t = result?.path else { throw Failure(text: "Moved to the Trash, but macOS did not say where.") }
        let r = Removed(original: path, trashed: t, inode: id.inode, device: id.device, bytes: bytes, reclaim: reclaim, date: Date(), label: label, restore: restore)
        do { try change { $0.insert(r, at: 0) } } catch {
            if Self.moveBack(t, path) { throw Failure(text: "Its removal could not be recorded, so it was put back.") }
            throw Failure(text: "It is in the Trash, but this could not be recorded. Use Put Back in Finder if you need it.")
        }
        return r
    }

    /// Part of the message when only a macOS privacy setting stands in the way, so the app can offer the way there.
    public static let privacyHint = "Full Disk Access"
    static func explain(_ e: NSError, _ path: String) -> Failure {
        var codes: [String] = [], n: NSError? = e, refused = false
        while let x = n {
            codes.append("\(x.domain) \(x.code)")
            if x.domain == NSCocoaErrorDomain && (x.code == NSFileWriteNoPermissionError || x.code == NSFileReadNoPermissionError) || x.domain == NSPOSIXErrorDomain && (x.code == Int(EPERM) || x.code == Int(EACCES)) { refused = true }
            n = x.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        let code = " (\(codes.joined(separator: ", ")))"
        guard refused else { return Failure(text: "macOS would not move it to the Trash: \(e.localizedDescription)" + code) }
        let dir = FS.parent(path)
        let locked = UInt32(UF_IMMUTABLE | SF_IMMUTABLE), system = UInt32(SF_RESTRICTED | SF_NOUNLINK)
        if let s = FS.info(path) {
            if s.st_flags & system != 0 { return Failure(text: "macOS protects this item from removal." + code) }
            if s.st_flags & locked != 0 { return Failure(text: "It is locked. In Finder, choose Get Info and turn off Locked." + code) }
            if s.st_uid != getuid() { return Failure(text: "It belongs to another user or to macOS. Remove it in Finder, which can ask for your password." + code) }
        }
        if let s = FS.info(dir), s.st_flags & (locked | system) != 0 { return Failure(text: "The folder it is in is locked. In Finder, choose Get Info for “\(FS.name(dir))” and turn off Locked." + code) }
        // Extended access bits from sys/kauth: may this item be deleted, may the folder lose a child?
        let mayDelete: Int32 = 1 << 12, mayRemoveChild: Int32 = 1 << 14
        if access(dir, W_OK) != 0 || access(dir, mayRemoveChild) != 0 && access(path, mayDelete) != 0 { return Failure(text: "Its permissions do not let you remove things from “\(FS.name(dir))”. Change them in Finder with Get Info." + code) }
        if FS.isRealDir(path), access(path, W_OK) != 0 { return Failure(text: "You may not change this folder. In Finder, choose Get Info and give yourself Read & Write." + code) }
        if let acl = acl_get_link_np(path, ACL_TYPE_EXTENDED) { acl_free(UnsafeMutableRawPointer(acl)); return Failure(text: "It has special permissions that may forbid removing it. Check Sharing & Permissions in Finder’s Get Info." + code) }
        return Failure(text: "macOS refused and did not say why. The file’s own permissions look fine, so a privacy setting may be the reason. Try turning on \(privacyHint) for diskSpacer, then open the app again." + code)
    }

    /// Exact package list of a removed Python environment, kept as a safety net.
    private func saveReceipt(_ path: String) {
        guard let env = PythonEnv(path: path) else { return }
        let dir = support.appendingPathComponent("Python environments")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = FS.tilde(path).replacingOccurrences(of: "/", with: "_") + "-\(Int(Date().timeIntervalSince1970)).txt"
        try? env.requirementsText().write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func isStillThere(_ r: Removed) -> Bool {
        guard r.trashed.contains("/.Trash"), let id = Self.identity(r.trashed) else { return false }
        return id.inode == r.inode && id.device == r.device
    }

    /// Moves without ever overwriting, even if something appears there this very moment.
    static func moveBack(_ from: String, _ to: String) -> Bool {
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return true }
        guard errno == ENOTSUP, let s = FS.info(from) else { return false }
        // exFAT and similar drives cannot do that. Claim the name with something empty, then move over it.
        if s.st_mode & S_IFMT == S_IFDIR {
            guard mkdir(to, 0o700) == 0 else { return false }
            if rename(from, to) == 0 { return true }
            let e = errno; rmdir(to); errno = e
        } else {
            let fd = open(to, O_CREAT | O_EXCL | O_WRONLY, 0o600)
            guard fd >= 0 else { return false }
            close(fd)
            if rename(from, to) == 0 { return true }
            let e = errno; if FS.info(to)?.st_size == 0 { unlink(to) }; errno = e
        }
        return false
    }

    public func putBack(_ r: Removed) throws {
        guard isStillThere(r) else { update(r.id, .missing); throw Failure(text: "It is no longer in the Trash.") }
        if r.isTrimmedGit {
            let aside = r.original + ".diskspacer-trimmed"
            guard !FS.exists(aside) else { throw Failure(text: "\(FS.name(aside)) is in the way.") }
            let repo = FS.parent(r.original)
            if let new = GitOps.newWork(in: repo, since: r.trashed) { throw Failure(text: "The project changed since: \(new). To get the old versions as well, run “git fetch --unshallow” in it instead.") }
            guard rename(r.original, aside) == 0 else { throw Failure(text: "Could not move the short history aside.") }
            guard rename(r.trashed, r.original) == 0 else { rename(aside, r.original); throw Failure(text: "Could not put the old history back.") }
            // Never erased here: it goes to the Trash like everything else.
            do { try trash(aside, bytes: 0, reclaim: 0, label: "Short git history of \(FS.name(repo))") }
            catch { update(r.id, .putBack); throw Failure(text: "The old history is back. The short one could not be moved to the Trash and is still at \(FS.tilde(aside)). \(error.localizedDescription)") }
        } else {
            guard !FS.exists(r.original) else { throw Failure(text: "Something new is already at \(FS.tilde(r.original)).") }
            try FileManager.default.createDirectory(atPath: FS.parent(r.original), withIntermediateDirectories: true)
            guard Self.moveBack(r.trashed, r.original) else { throw Failure(text: "Could not move it back: \(String(cString: strerror(errno)))") }
        }
        update(r.id, .putBack)
    }

    /// Erases one item for good. Works only on the exact object this app put in the Trash.
    public func free(_ r: Removed) throws {
        guard isStillThere(r) else { update(r.id, .missing); throw Failure(text: "It is no longer in the Trash.") }
        do { try FileManager.default.removeItem(atPath: r.trashed) }
        catch {
            // Read-only folders (package caches use them) refuse deletion until they are writable.
            var stack = [r.trashed]
            while let d = stack.popLast() {
                guard let s = FS.info(d), s.st_mode & S_IFMT == S_IFDIR else { continue }
                chmod(d, s.st_mode | 0o700)
                for n in FS.list(d) { stack.append(d + "/" + n) }
            }
            do { try FileManager.default.removeItem(atPath: r.trashed) } catch { throw Failure(text: "Could not erase it: \(error.localizedDescription)") }
        }
        update(r.id, .freed)
    }

    public func trimGit(_ repo: String, bytes: Int64) throws -> Removed {
        let old = try GitOps(repo: repo).prepareTrim()
        do {
            var r = try trash(old, bytes: bytes, reclaim: bytes, label: "Old git history of \(FS.name(repo))", restore: "cd '\(repo)' && git fetch --unshallow --tags")
            r.original = repo + "/.git"; r.isTrimmedGit = true
            try change { l in if let i = l.firstIndex(where: { $0.id == r.id }) { l[i] = r } }
            return r
        } catch {
            // Could not reach the Trash: put everything back the way it was.
            let git = repo + "/.git", new = repo + "/.git.diskspacer-new"
            if rename(git, new) == 0 { if rename(old, git) == 0 { try? FileManager.default.removeItem(atPath: new) } else { rename(new, git) } }
            throw error
        }
    }

    /// Notices items that were restored or erased in Finder.
    public func refresh() {
        lock.withLock { reload() }
        for r in history where r.state == .inTrash {
            // Without Full Disk Access the Trash cannot be read; only a definite "not found" counts.
            var s = stat()
            if lstat(r.trashed, &s) != 0 { if errno == ENOENT { update(r.id, .missing) } }
            // The Trash reuses names: another item may sit there now.
            else if UInt64(s.st_ino) != r.inode || s.st_dev != r.device { update(r.id, .missing) }
        }
    }

    public func forgetFinished() { try? change { $0.removeAll { $0.state != .inTrash } } }
}
