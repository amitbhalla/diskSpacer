import Foundation
import DiskCore

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
func fail(_ m: String) -> Never { FileHandle.standardError.write(Data((m + "\n").utf8)); exit(1) }
guard let cmd = args.first else { fail("""
dscli scan <folder>             totals by kind
dscli suggest <folder>          what can be cleared, with every check
dscli prove <folder>            download package originals from npm and compare every file
dscli guard <path>              would the hard limits allow removal?
dscli assess <path>             warnings shown before a manual removal
dscli requirements <venv>       write a requirements file next to a Python environment
dscli trash <path>…             move to Trash and record it
dscli history | putback <n> | free <n>
dscli compact <repo> | trim <repo>
""") }
let paths = Array(args.dropFirst())
func session(_ p: String) -> ScanSession {
    let s = ScanSession(path: p); let d = DispatchSemaphore(value: 0)
    s.onDone = { d.signal() }; s.start(); d.wait(); return s
}
let remover = Remover()
switch cmd {
case "scan":
    let s = session(paths[0]), p = s.scanner.progress, r = s.tree.root
    print("\(p.files) files, \(p.folders) folders, \(r.alloc) bytes (\(Fmt.bytes(r.alloc))) in \(String(format: "%.2f", p.seconds)) s, \(p.unreadableCount) unreadable")
    for k in Kind.allCases where r.kinds[Int(k.rawValue)] > 0 { print("  \(k.title): \(Fmt.bytes(r.kinds[Int(k.rawValue)]))") }
    print("  clearable marks: \(Fmt.bytes(r.clearable))")
case "suggest":
    let s = session(paths[0]), all = s.suggestions()
    for t in [Tier.safe, .review] {
        let l = all.filter { $0.tier == t && $0.action == .trash }
        print("\n=== \(t.rawValue.uppercased()): \(l.count) items, frees \(Fmt.bytes(s.tree.reclaimable(paths: l.flatMap(\.paths)))) together")
        for x in all where x.tier == t {
            print("\(Fmt.bytes(x.alloc)) on disk, frees \(Fmt.bytes(x.reclaim))  [\(x.rule)] \(x.title)  —  \(x.location)  used \(Date(timeIntervalSince1970: Double(x.lastUsed)).formatted(date: .numeric, time: .omitted))")
            for c in x.checks { print("    \(c.state == .pass ? "✓" : "!") \(c.text)") }
            if let c = x.command { print("    $ \(c)") }
        }
    }
case "prove": // downloads package originals from the npm registry and judges the folders again
    let s = session(paths[0]), open = s.suggestions(minimum: 0).filter { !$0.missingOriginals.isEmpty }, wanted = open.flatMap(\.missingOriginals)
    print("\(open.count) folders need \(Set(wanted).count) packages")
    let failed = await Originals.shared.fetch(wanted)
    print("could not download: \(failed)")
    for x in s.reevaluate(open.map(\.id)) { print(x.tier.rawValue, x.location, x.cautions) }
case "guard": print(Guardrail.blockReason(paths[0]).map { "BLOCKED: \($0)" } ?? "allowed")
case "assess":
    let s = session(paths[0])
    print(Assessor.assess(s.tree.rootPath, tree: s.tree, inUse: .snapshot(), refs: References(home: FS.home)))
case "requirements":
    guard let e = PythonEnv(path: paths[0]) else { fail("Not a Python environment") }
    do { let r = try e.writeRequirements(project: (paths[0] as NSString).deletingLastPathComponent); print(r.file, r.packages, r.verified ? "verified" : "NOT verified", r.message) } catch { fail(error.localizedDescription) }
case "trash":
    for p in paths { do { let r = try remover.trash(p, bytes: 0, reclaim: 0, label: p); print("trashed → \(r.trashed)") } catch { print("REFUSED \(p): \(error.localizedDescription)") } }
case "history": for (i, r) in remover.history.enumerated() { print(i, r.state.rawValue, r.original, "→", r.trashed) }
case "putback": do { try remover.putBack(remover.history[Int(paths[0])!]); print("ok") } catch { fail(error.localizedDescription) }
case "free": do { try remover.free(remover.history[Int(paths[0])!]); print("ok") } catch { fail(error.localizedDescription) }
case "compact": do { print("saved", Fmt.bytes(try GitOps(repo: paths[0]).compact())) } catch { fail(error.localizedDescription) }
case "trim": do { print("old history →", try remover.trimGit(paths[0], bytes: 0).trashed) } catch { fail(error.localizedDescription) }
default: fail("Unknown command")
}
