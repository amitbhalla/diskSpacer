import Foundation

/// The two space savers for git repositories. Neither ever touches working files.
public struct GitOps: Sendable {
    public let repo: String
    var gitDir: String { repo + "/.git" }
    public init(repo: String) { self.repo = repo }
    public struct Failure: LocalizedError { let text: String; public var errorDescription: String? { text } }

    private func out(_ a: [String], timeout: TimeInterval = 60) -> String? {
        let r = Git.run(a, in: repo, timeout: timeout)
        return r.ok ? r.out.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    func objectCounts() -> (loose: Int, looseBytes: Int64, packs: Int) {
        var d: [String: Int64] = [:]
        for l in (out(["count-objects", "-v"]) ?? "").split(separator: "\n") {
            let p = l.split(separator: ":"); if p.count == 2 { d[String(p[0])] = Int64(p[1].trimmingCharacters(in: .whitespaces)) }
        }
        return (Int(d["count"] ?? 0), (d["size"] ?? 0) * 1024, Int(d["packs"] ?? 0))
    }

    var commitCount: String { Int(out(["rev-list", "--all", "--count"]) ?? "").map(Fmt.count) ?? "Many" }
    var remoteURL: String? { out(["remote", "get-url", "origin"]) }
    var originDescription: String {
        guard var u = remoteURL else { return "the remote" }
        if let r = u.range(of: "@"), let s = u.range(of: "://"), r.lowerBound > s.lowerBound { u.removeSubrange(s.upperBound..<r.upperBound) } // never show tokens
        return u.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "git@", with: "").replacingOccurrences(of: ".git", with: "")
    }

    private var isBusy: Bool {
        ["index.lock", "HEAD.lock", "gc.pid", "MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "shallow.lock", "packed-refs.lock"]
            .contains { FS.exists(gitDir + "/" + $0) }
    }

    /// Why packing must not run, or nil when it is fine.
    func compactBlocker() -> String? {
        if !FS.isRealDir(gitDir) { return "This is not a normal git folder." }
        if isBusy { return "Git is in the middle of something in this repository." }
        if FS.exists(gitDir + "/objects/info/alternates") { return "This repository borrows objects from another one." }
        if out(["config", "--get", "extensions.partialClone"]) != nil { return "This is a partial clone." }
        return nil
    }

    /// Checks for trimming history, or nil if this repository does not qualify at all.
    func trimChecks() -> [Check]? {
        guard compactBlocker() == nil, !FS.exists(gitDir + "/shallow"), !FS.exists(gitDir + "/modules"), !FS.exists(gitDir + "/lfs/objects"),
              FS.list(gitDir + "/worktrees").isEmpty, let url = remoteURL, !url.isEmpty,
              url.hasPrefix("http") || url.hasPrefix("git@") || url.hasPrefix("ssh://") || ProcessInfo.processInfo.environment["DISKSPACER_TEST"] != nil else { return nil }
        guard out(["remote"]) == "origin", out(["symbolic-ref", "-q", "HEAD"]) != nil,
              let branches = out(["for-each-ref", "--format=%(refname)", "refs/heads"]), branches.split(separator: "\n").count == 1,
              out(["rev-list", "--count", "HEAD", "--branches", "--not", "--remotes"]) == "0",
              onlyOrdinaryRefs else { return nil }
        // Commits only the reflog remembers (amended or reset away) are not on the remote.
        guard out(["rev-list", "--count", "--reflog", "--not", "--remotes", "--tags", "HEAD"]) == "0" else { return nil }
        let tags = tagsBeyondRemote
        return [.pass("Every commit on your branch is already online"), tags == 0 ? .pass("Every tag is already online") : .pass("The server must confirm \(tags) tagged versions before anything changes"), .pass("No stashes, extra branches or worktrees"), .pass("The old history goes to the Trash, so you can still put it back")]
    }

    /// Anything besides branches, tags and copies of the server's branches (stashes, notes, backups) exists only here.
    private var onlyOrdinaryRefs: Bool {
        guard let all = out(["for-each-ref", "--format=%(refname)"]) else { return false }
        return all.split(separator: "\n").allSatisfy { r in ["refs/heads/", "refs/tags/", "refs/remotes/origin/"].contains { r.hasPrefix($0) } }
    }

    /// Asks the server what it has now. The local copy of its branches can be out of date, for example after a branch was deleted there.
    private func everythingIsOnline() -> Bool {
        guard let remote = out(["ls-remote", "--heads", "--tags", "origin"], timeout: 120) else { return false }
        let tips = Set(remote.split(separator: "\n").compactMap { $0.split(separator: "\t").first.map(String.init) })
        guard !tips.isEmpty, tips.count <= 3000 else { return false }
        let known = tips.filter { Git.run(["cat-file", "-e", $0], in: repo).ok }.sorted()
        guard !known.isEmpty else { return false }
        return out(["rev-list", "--count", "--all", "--reflog", "HEAD", "--not"] + known, timeout: 300) == "0"
    }

    private var tagsBeyondRemote: Int { Int(out(["rev-list", "--count", "--tags", "--not", "--remotes"]) ?? "") ?? 1 }

    /// Every local tag must exist on the server and point at the same thing.
    private func tagsAreOnline() -> Bool {
        guard let local = out(["for-each-ref", "--format=%(objectname) %(refname)", "refs/tags"]), let remote = out(["ls-remote", "--tags", "origin"], timeout: 120) else { return false }
        let online = Set(remote.split(separator: "\n").map { $0.replacingOccurrences(of: "\t", with: " ") })
        return local.split(separator: "\n").allSatisfy { online.contains(String($0)) }
    }

    func currentVersionSize() -> Int64 {
        // Upper bound: size of all files in the current version, before compression.
        let r = out(["ls-tree", "-r", "-l", "HEAD"]) ?? ""
        var t: Int64 = 1_000_000
        for l in r.split(separator: "\n") { let p = l.split(separator: " ", omittingEmptySubsequences: true); if p.count > 3 { t += Int64(p[3].prefix { $0 != "\t" }) ?? 0 } }
        return t
    }

    private func gitSize() -> Int64 {
        var total: Int64 = 0
        let e = FileManager.default.enumerator(atPath: gitDir)
        while let p = e?.nextObject() as? String { if let s = FS.info(gitDir + "/" + p), s.st_mode & S_IFMT == S_IFREG { total += Int64(s.st_blocks) * 512 } }
        return total
    }

    private func refs() -> String? { out(["for-each-ref", "--format=%(refname) %(objectname)"]) }

    /// Packs loose objects. `-k` keeps unreachable objects, so this cannot lose anything.
    public func compact() throws -> Int64 {
        if let b = compactBlocker() { throw Failure(text: b) }
        let before = gitSize(), refsBefore = refs(), head = out(["rev-parse", "HEAD"])
        guard Git.run(["fsck", "--connectivity-only", "--no-dangling"], in: repo, timeout: 600).ok else { throw Failure(text: "Git found a problem in this repository, so nothing was changed.") }
        let r = Git.run(["repack", "-a", "-d", "-k", "-q"], in: repo, timeout: 1800)
        guard r.ok else { throw Failure(text: "Git could not pack this repository: \(r.err.prefix(200))") }
        Git.run(["prune-packed", "-q"], in: repo, timeout: 300)
        guard Git.run(["fsck", "--connectivity-only", "--no-dangling"], in: repo, timeout: 600).ok, refs() == refsBefore, out(["rev-parse", "HEAD"]) == head else {
            throw Failure(text: "Packing finished, but git’s check afterwards was not clean. Look at this repository before removing anything else.")
        }
        return max(0, before - gitSize())
    }

    /// What was added to a trimmed repository since the trim, or nil if the old history still covers everything.
    static func newWork(in repo: String, since old: String) -> String? {
        func now(_ a: [String]) -> String? { let r = Git.run(a, in: repo, timeout: 120); return r.ok ? r.out : nil }
        func then(_ a: [String]) -> String? { let r = Git.run(["--git-dir=" + old, "--work-tree=" + repo] + a, in: repo, timeout: 120); return r.ok ? r.out : nil }
        let refs = ["for-each-ref", "--format=%(refname) %(objectname)"]
        guard let a = now(refs), let b = then(refs), let ha = now(["symbolic-ref", "HEAD"]), let hb = then(["symbolic-ref", "HEAD"]),
              let ia = now(["ls-files", "-s", "-z"]), let ib = then(["ls-files", "-s", "-z"]), let log = now(["rev-list", "--no-walk", "--reflog", "--all", "HEAD"]) else { return "git could not compare the two histories" }
        let before = Set(b.split(separator: "\n"))
        if let x = a.split(separator: "\n").first(where: { !before.contains($0) }) { return "\(x.split(separator: " ")[0]) is new or has moved" }
        if ha != hb { return "another branch is checked out" }
        if ia != ib { return "files were staged" }
        for c in Set(log.split(separator: "\n")) where then(["cat-file", "-e", String(c)]) == nil { return "there are new commits" }
        return nil
    }

    /// Builds a new .git holding only the current version, proves it equivalent, then swaps it in.
    /// Returns the path of the old .git, which the caller moves to the Trash. On any failure the repo is untouched.
    func prepareTrim() throws -> String {
        guard trimChecks() != nil else { throw Failure(text: "This repository has work that exists only on this Mac, so its history was left alone.") }
        guard tagsAreOnline() else { throw Failure(text: "Some tagged versions could not be confirmed online, so the history was left alone.") }
        guard everythingIsOnline() else { throw Failure(text: "Some versions on this Mac are not on the server any more, or it did not answer, so the history was left alone.") }
        guard let head = out(["rev-parse", "HEAD"]), let branch = out(["symbolic-ref", "HEAD"]), let url = remoteURL else { throw Failure(text: "Could not read the current version.") }
        let refsBefore = refs(), indexBefore = out(["ls-files", "-s", "-z"])
        let statusBefore = Git.run(["status", "--porcelain", "-z"], in: repo, timeout: 120)
        guard statusBefore.ok else { throw Failure(text: "Could not read the state of the working files.") }
        // Built inside .git, where git does not mistake it for one of your files.
        let fresh = gitDir + "/diskspacer-new", old = repo + "/.git.diskspacer-old"
        guard !FS.exists(fresh), !FS.exists(old) else { throw Failure(text: "A leftover .git.diskspacer folder is in the way. Look at it first.") }
        let fm = FileManager.default
        var done = false
        defer { if !done { try? fm.removeItem(atPath: fresh) } }

        func new(_ a: [String], timeout: TimeInterval = 60) -> Shell.Output { Git.run(["--git-dir=" + fresh, "--work-tree=" + repo] + a, in: repo, timeout: timeout) }
        guard new(["init", "-q"]).ok else { throw Failure(text: "Could not prepare a new git folder.") }
        for item in ["config", "description", "info", "hooks", "index"] where FS.exists(gitDir + "/" + item) {
            try? fm.removeItem(atPath: fresh + "/" + item)
            try fm.copyItem(atPath: gitDir + "/" + item, toPath: fresh + "/" + item)
        }
        // Fetching this exact commit proves the remote still has it.
        let f = new(["fetch", "-q", "--depth", "1", "--no-tags", url, head], timeout: 900)
        guard f.ok else { throw Failure(text: "The server did not hand over the current version, so the history was kept. \(f.err.split(separator: "\n").first.map(String.init) ?? "")") }
        let short = branch.replacingOccurrences(of: "refs/heads/", with: "")
        guard new(["update-ref", branch, head]).ok, new(["symbolic-ref", "HEAD", branch]).ok, new(["update-ref", "refs/remotes/origin/" + short, head]).ok,
              new(["fsck", "--connectivity-only"], timeout: 300).ok, new(["rev-parse", "HEAD"]).out.trimmingCharacters(in: .whitespacesAndNewlines) == head else {
            throw Failure(text: "The new history did not pass git’s check, so nothing was changed.")
        }
        let st = new(["status", "--porcelain", "-z"], timeout: 120)
        guard st.ok, st.out == statusBefore.out else { throw Failure(text: "The result did not match your working files exactly, so nothing was changed.") }
        guard !isBusy, out(["rev-parse", "HEAD"]) == head, refsBefore != nil, refs() == refsBefore, indexBefore != nil, out(["ls-files", "-s", "-z"]) == indexBefore else { throw Failure(text: "Git was used in this repository in the meantime. Nothing was changed.") }
        guard rename(gitDir, old) == 0 else { throw Failure(text: "Could not move the old history aside.") }
        guard rename(old + "/diskspacer-new", gitDir) == 0 else { rename(old, gitDir); throw Failure(text: "Could not put the new history in place. The old one is back.") }
        done = true
        return old
    }
}
