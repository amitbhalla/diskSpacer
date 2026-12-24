import Foundation

/// Which running programs have files open, or are working, inside a folder.
public struct InUse: Sendable {
    struct Use: Sendable { let command: String; let path: String; let isCwd: Bool }
    var uses: [Use]
    /// False when the system would not tell us; callers must then not claim "nothing is using this".
    public var reliable: Bool

    /// Programs that load a project's packages or build output while merely working in its folder.
    static let runtimes = ["node", "npm", "pnpm", "yarn", "bun", "deno", "next", "vite", "esbuild", "tsx", "python", "uvicorn", "gunicorn", "uv", "pip", "jupyter", "cargo", "rustc", "rust-analyzer", "swift", "xcodebuild", "sourcekit", "make", "ninja", "cmake", "ruby", "java", "gradle", "manim", "ffmpeg", "blender"]
    static let selfNames: Set<String> = ["diskSpacer", "dscli", "lsof"]
    /// Spotlight and Quick Look open files for a moment to index or preview them. They need nothing from the folder.
    static let passingReaders = ["mdworker", "mds", "quicklook", "QuickLook"]
    static func ignores(_ command: String) -> Bool { selfNames.contains(command) || passingReaders.contains { command.hasPrefix($0) } }

    public static func snapshot() -> InUse {
        let r = Shell.run("/usr/sbin/lsof", ["-n", "-P", "-w", "-u", NSUserName(), "-F", "cfn"], timeout: 40)
        var uses: [Use] = [], cmd = "", fd = ""
        for line in r.out.split(separator: "\n") {
            switch line.first {
            case "c": cmd = String(line.dropFirst())
            case "f": fd = String(line.dropFirst())
            case "n":
                let p = line.dropFirst()
                if p.hasPrefix("/"), !p.hasPrefix("/dev/"), !p.hasPrefix("/System/"), !p.hasPrefix("/usr/") {
                    uses.append(Use(command: cmd, path: String(p), isCwd: fd == "cwd"))
                }
            default: break
            }
        }
        return InUse(uses: uses, reliable: r.status != -2 && uses.count > 5)
    }

    /// Program with a file open inside `path`, or whose working folder is inside `project`.
    func user(of path: String, project: String?) -> String? {
        for u in uses where !Self.ignores(u.command) {
            if FS.isInside(u.path, path) { return u.command }
            if let project, u.isCwd, FS.isInside(u.path, project), Self.runtimes.contains(where: { u.command.lowercased().hasPrefix($0) }) { return u.command }
        }
        return nil
    }
}

/// Things on this Mac that point at a path: background jobs, command symlinks, shell and tool settings.
public struct References: Sendable {
    struct Source: Sendable { let label: String; let text: String; let isJob: Bool }
    var sources: [Source] = []
    var links: [(link: String, target: String)] = []
    let home: String

    public init(home: String) {
        self.home = home
        let fm = FileManager.default
        for dir in [home + "/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"] {
            for f in FS.list(dir) where f.hasSuffix(".plist") {
                guard let data = fm.contents(atPath: dir + "/" + f),
                      let obj = try? PropertyListSerialization.propertyList(from: data, format: nil) else { continue }
                var strings: [String] = []
                func walk(_ x: Any) {
                    if let s = x as? String { strings.append(s) }
                    else if let a = x as? [Any] { a.forEach(walk) }
                    else if let d = x as? [String: Any] { d.values.forEach(walk) }
                }
                walk(obj)
                sources.append(Source(label: "background job \(f)", text: strings.joined(separator: "\n"), isJob: true))
            }
        }
        let cron = Shell.run("/usr/bin/crontab", ["-l"], timeout: 5)
        if cron.ok { sources.append(Source(label: "your crontab", text: cron.out, isJob: true)) }
        var files = [".zshrc", ".zshenv", ".zprofile", ".bashrc", ".bash_profile", ".profile", ".claude.json", ".claude/settings.json",
                     ".claude/settings.local.json", ".codex/config.toml", ".config/fish/config.fish",
                     "Library/Application Support/Claude/claude_desktop_config.json"].map { home + "/" + $0 }
        let skills = home + "/.claude/skills"
        for s in FS.list(skills) {
            for sub in ["", "/scripts", "/references"] {
                for f in FS.list(skills + "/" + s + sub) where [".md", ".py", ".sh", ".js", ".json"].contains(where: { f.hasSuffix($0) }) {
                    files.append(skills + "/" + s + sub + "/" + f)
                }
            }
        }
        for f in files {
            if let t = FS.text(f, limit: 20_000_000) {
                // Tool settings list every project ever opened, so only exact mentions of the folder itself count there.
                sources.append(Source(label: FS.tilde(f), text: t, isJob: false))
            }
        }
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/bin", home + "/.cargo/bin", "/Applications", home + "/Applications"] {
            for f in FS.list(dir) {
                let p = dir + "/" + f
                guard let s = FS.info(p), s.st_mode & S_IFMT == S_IFLNK else { continue }
                links.append((p, Scanner.canonical(p)))
            }
        }
    }

    /// Who depends on `path`. Background jobs count when they mention the project at all.
    func dependant(on path: String, project: String?) -> String? {
        for l in links where FS.isInside(l.target, path) { return "the command \(FS.tilde(l.link))" }
        for s in sources {
            if mentions(s.text, path) { return s.label }
            if s.isJob, let project, project != home, mentions(s.text, project) { return s.label }
        }
        return nil
    }

    private func mentions(_ text: String, _ path: String) -> Bool {
        var forms = [path]
        if FS.isInside(path, home) && path != home {
            let rel = path.dropFirst(home.count)
            forms += ["~" + rel, "$HOME" + rel, "${HOME}" + rel]
        }
        for f in forms {
            var from = text.startIndex
            while let r = text.range(of: f, options: .literal, range: from..<text.endIndex) {
                if r.upperBound == text.endIndex { return true }
                let c = text[r.upperBound]
                if !(c.isLetter || c.isNumber || c == "-" || c == "_" || c == ".") { return true }
                from = r.upperBound
            }
        }
        return false
    }
}

public enum Git {
    static let safeArgs = ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "gc.auto=0", "-c", "maintenance.auto=false"]

    @discardableResult
    static func run(_ args: [String], in dir: String, timeout: TimeInterval = 30) -> Shell.Output {
        Shell.run("/usr/bin/git", safeArgs + args, cwd: dir, env: ["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "GIT_SSH_COMMAND": "ssh -o BatchMode=yes"], timeout: timeout)
    }

    /// Nearest folder at or above `path` that is a git checkout.
    static func repo(above path: String) -> String? {
        var p = path
        while p.count > 1 {
            if FS.exists(p + "/.git") { return p }
            p = FS.parent(p)
        }
        return nil
    }

    enum Tracking { case tracked(Int), untracked, noRepo, unknown }

    /// Whether any file below `path` is under version control in the surrounding repo.
    static func tracking(_ path: String) -> Tracking {
        guard let repo = repo(above: FS.parent(path)) else { return .noRepo }
        let r = run(["ls-files", "-z", "--", path], in: repo)
        guard r.ok else { return .unknown }
        let n = r.out.split(separator: "\0").count
        return n == 0 ? .untracked : .tracked(n)
    }

    public struct Status: Sendable {
        public var uncommitted = 0
        public var unpushed = 0
        public var stashes = 0
        public var hasRemote = false
        public var readable = true
        /// True when deleting the checkout would lose nothing that a fresh clone would not bring back.
        public var fullyPushed: Bool { readable && hasRemote && uncommitted == 0 && unpushed == 0 && stashes == 0 }
    }

    public static func status(_ repo: String) -> Status {
        var s = Status()
        let st = run(["status", "--porcelain", "-z", "--untracked-files=normal"], in: repo, timeout: 60)
        s.readable = st.ok
        s.uncommitted = st.out.split(separator: "\0").count
        s.hasRemote = !run(["remote"], in: repo).out.isEmpty
        let un = run(["rev-list", "--count", "HEAD", "--branches", "--tags", "--not", "--remotes"], in: repo)
        if let n = Int(un.out.trimmingCharacters(in: .whitespacesAndNewlines)), un.ok { s.unpushed = n }
        else if run(["rev-parse", "-q", "--verify", "HEAD"], in: repo).ok { s.readable = false } // never treat "could not tell" as "all pushed"
        s.stashes = run(["stash", "list"], in: repo).out.split(separator: "\n").count
        return s
    }
}
