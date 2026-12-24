import Foundation
import Darwin
import os

public struct ScanProgress: Sendable {
    public var files = 0
    public var folders = 0
    public var bytes: Int64 = 0
    public var unreadable: [String] = []
    public var unreadableCount = 0
    public var currentPath = ""
    public var finished = false
    public var cancelled = false
    public var seconds: Double = 0
    public init() {}
}

/// Parallel folder reader. Uses getattrlistbulk, which returns a whole folder's metadata per system call.
/// Read-only: never follows symlinks, never leaves the volume, never triggers iCloud downloads.
public final class Scanner: @unchecked Sendable {
    public let tree: FileTree
    /// Called on a scanner thread, once per folder, as soon as everything below it is known.
    public var onFolderComplete: ((DirNode, String) -> Void)?
    public var onFinish: ((ScanProgress) -> Void)?

    private struct Work { let node: DirNode; let path: String }
    private let cond = NSCondition()
    private var queue: [Work] = []
    private var active = 0
    private var stopped = false
    private var progressState = ScanProgress()
    private let started = Date()
    private var seenLinks = Set<UInt64>() // guarded by tree lock
    private let skip: Set<String>

    public init(path: String) {
        let real = Self.canonical(path)
        tree = FileTree(rootPath: real)
        // Scanning "/" would otherwise count the data volume twice through firmlinks.
        skip = ["/System/Volumes", "/Volumes", "/dev", "/net", "/home", "/cores"].filter { real != $0 && !real.hasPrefix($0 + "/") }.reduce(into: []) { $0.insert($1) }
    }

    public static func canonical(_ path: String) -> String {
        guard let c = realpath(path, nil) else { return path }
        defer { free(c) }
        return String(cString: c)
    }

    public func start(threads: Int = max(4, ProcessInfo.processInfo.activeProcessorCount)) {
        var st = stat()
        if lstat(tree.rootPath, &st) == 0 {
            tree.locked {
                tree.root.mtime = Int32(clamping: st.st_mtimespec.tv_sec)
                tree.root.created = Int32(clamping: st.st_birthtimespec.tv_sec)
                let parts = tree.rootPath.split(separator: "/").map(String.init)
                var c = Kind.Context.none
                for p in parts { c = Kind.context(dir: p, siblings: nil, inherited: c) }
                tree.root.context = c
            }
        }
        queue = [Work(node: tree.root, path: tree.rootPath)]
        let group = DispatchGroup()
        for i in 0..<threads {
            group.enter()
            let t = Thread { [self] in worker(); group.leave() }
            t.name = "scan-\(i)"
            t.qualityOfService = .userInitiated
            t.stackSize = 1 << 20
            t.start()
        }
        group.notify(queue: .global()) { [self] in
            cond.lock()
            progressState.finished = true
            progressState.cancelled = stopped
            progressState.seconds = Date().timeIntervalSince(started)
            let p = progressState
            cond.unlock()
            onFinish?(p)
        }
    }

    public func cancel() { cond.lock(); stopped = true; queue.removeAll(); cond.broadcast(); cond.unlock() }

    public var progress: ScanProgress {
        cond.lock(); defer { cond.unlock() }
        var p = progressState
        if !p.finished { p.seconds = Date().timeIntervalSince(started) }
        return p
    }

    private func worker() {
        let size = 256 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buf.deallocate() }
        while true {
            cond.lock()
            while queue.isEmpty && active > 0 && !stopped { cond.wait() }
            guard !stopped, let w = queue.popLast() else { cond.broadcast(); cond.unlock(); return }
            active += 1
            progressState.currentPath = w.path
            cond.unlock()

            let children = autoreleasepool { read(w, buf, size) }

            cond.lock()
            active -= 1
            if !stopped { queue.append(contentsOf: children) }
            if children.count > 1 || (queue.isEmpty && active == 0) { cond.broadcast() } else if children.count == 1 { cond.signal() }
            cond.unlock()
        }
    }

    private struct RawShared { var index: Int32; var refs: UInt32; var key: UInt64; var alloc: Int64; var priv: Int64; var hard: Bool }

    private func read(_ w: Work, _ buf: UnsafeMutableRawPointer, _ size: Int) -> [Work] {
        var dirs: [DirNode] = []
        var files: [FileEntry] = []
        var shared: [RawShared] = []
        var failed = false
        var subErrors: [String] = []
        var noDescend = Set<ObjectIdentifier>()

        // O_NOFOLLOW: a folder swapped for a symlink mid-scan is not followed.
        let fd = open(w.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 { failed = errno != ENOENT } else {
            defer { close(fd) }
            var al = attrlist()
            al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            al.commonattr = 0x8000_0000 | UInt32(ATTR_CMN_NAME) | UInt32(ATTR_CMN_OBJTYPE) | UInt32(ATTR_CMN_CRTIME)
                | UInt32(ATTR_CMN_MODTIME) | UInt32(ATTR_CMN_CHGTIME) | UInt32(ATTR_CMN_FLAGS) | UInt32(ATTR_CMN_FILEID)
            al.dirattr = UInt32(ATTR_DIR_MOUNTSTATUS)
            al.fileattr = UInt32(ATTR_FILE_LINKCOUNT) | UInt32(ATTR_FILE_TOTALSIZE) | UInt32(ATTR_FILE_ALLOCSIZE)
            al.forkattr = UInt32(ATTR_CMNEXT_PRIVATESIZE) | UInt32(ATTR_CMNEXT_CLONEID) | UInt32(ATTR_CMNEXT_CLONE_REFCNT)
            var ext = true
            var first = true
            loop: while true {
                let n = getattrlistbulk(fd, &al, buf, size, UInt64(FSOPT_PACK_INVAL_ATTRS) | (ext ? UInt64(FSOPT_ATTR_CMN_EXTENDED) : 0))
                if n == 0 { break }
                if n < 0 {
                    if errno == EINTR { continue }
                    if first && ext { ext = false; al.forkattr = 0; continue } // volume without clone support
                    failed = true; break
                }
                first = false
                var p = buf
                for _ in 0..<n {
                    let len = Int(p.loadUnaligned(as: UInt32.self))
                    var q = p + 4 + MemoryLayout<attribute_set_t>.size
                    let ref = q.loadUnaligned(as: attrreference_t.self)
                    let name = String(cString: (q + Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                    q += MemoryLayout<attrreference_t>.size
                    let type = q.loadUnaligned(as: UInt32.self); q += 4
                    let created = Int32(clamping: q.loadUnaligned(as: Int.self)); q += 16
                    let mtime = Int32(clamping: q.loadUnaligned(as: Int.self)); q += 16
                    let changed = Int32(clamping: q.loadUnaligned(as: Int.self)); q += 16
                    let flags = q.loadUnaligned(as: UInt32.self); q += 4
                    let inode = q.loadUnaligned(as: UInt64.self); q += 8
                    p += len
                    let dataless = flags & 0x4000_0000 != 0 // SF_DATALESS: contents live in iCloud only
                    if type == VDIR.rawValue {
                        let mount = q.loadUnaligned(as: UInt32.self)
                        let d = DirNode(name: name, parent: w.node)
                        d.mtime = mtime; d.created = created
                        dirs.append(d)
                        if dataless || mount & UInt32(DIR_MNTSTATUS_MNTPOINT) != 0 || skip.contains(FileTree.join(w.path, name)) {
                            noDescend.insert(ObjectIdentifier(d))
                        }
                    } else {
                        var links: UInt32 = 1, total: Int64 = 0, alloc: Int64 = 0
                        links = q.loadUnaligned(as: UInt32.self); q += 4
                        total = q.loadUnaligned(as: Int64.self); q += 8
                        alloc = max(0, q.loadUnaligned(as: Int64.self)); q += 8
                        if type == VREG.rawValue {
                            if links > 1 {
                                shared.append(RawShared(index: Int32(files.count), refs: links, key: inode | 1 << 63, alloc: alloc, priv: 0, hard: true))
                            } else if ext && alloc > 0 {
                                let priv = q.loadUnaligned(as: Int64.self)
                                let clone = (q + 8).loadUnaligned(as: UInt64.self)
                                let refs = (q + 16).loadUnaligned(as: UInt32.self)
                                if priv < alloc && refs > 1 {
                                    shared.append(RawShared(index: Int32(files.count), refs: refs, key: clone, alloc: alloc, priv: max(0, priv), hard: false))
                                }
                            }
                        }
                        files.append(FileEntry(name: name, alloc: alloc, logical: total, mtime: mtime, created: created, changed: changed, kind: .other,
                                               isSymlink: type == VLNK.rawValue, isCloudOnly: dataless))
                    }
                }
            }
        }
        if failed { subErrors.append(w.path) }

        let ctx = w.node.context
        for i in files.indices { files[i].kind = Kind.of(name: files[i].name, context: ctx) }
        if !dirs.isEmpty {
            let needsSiblings = ctx == .none && dirs.contains { $0.name == "target" || $0.name == ".build" }
            let siblings = needsSiblings ? Set(files.map(\.name)) : nil
            for d in dirs { d.context = Kind.context(dir: d.name, siblings: siblings, inherited: ctx) }
        }

        var work: [Work] = []
        var completed: [DirNode] = []
        var bytes: Int64 = 0
        tree.locked {
            let node = w.node
            var kinds = KindTotals()
            var logical: Int64 = 0
            var latest: Int32 = 0
            var keep: [SharedFile] = []
            for s in shared {
                if s.hard && !seenLinks.insert(s.key).inserted { files[Int(s.index)].alloc = 0 }
                keep.append(SharedFile(index: s.index, refs: s.refs, key: s.key, alloc: s.alloc, privateBytes: s.priv))
            }
            for f in files {
                bytes += f.alloc; logical += f.logical
                kinds[Int(f.kind.rawValue)] &+= f.alloc
                if f.mtime > latest { latest = f.mtime }
            }
            node.files = files
            node.dirs = dirs
            node.shared = keep.isEmpty ? nil : keep
            node.unreadable = failed
            let descend = dirs.filter { !noDescend.contains(ObjectIdentifier($0)) }
            for d in dirs where noDescend.contains(ObjectIdentifier(d)) { d.pending = 0 }
            node.pending = Int32(descend.count)
            var p: DirNode? = node
            while let q = p {
                q.alloc += bytes; q.logical += logical; q.kinds &+= kinds
                q.fileCount += files.count; q.dirCount += dirs.count
                if latest > q.latest { q.latest = latest }
                p = q.parent
            }
            if descend.isEmpty {
                var c: DirNode? = node
                while let q = c {
                    completed.append(q)
                    guard let up = q.parent else { break }
                    up.pending -= 1
                    c = up.pending == 0 ? up : nil
                }
            }
            work = descend.map { Work(node: $0, path: FileTree.join(w.path, $0.name)) }
        }
        cond.lock()
        progressState.files += files.count
        progressState.folders += 1
        progressState.bytes += bytes
        if !subErrors.isEmpty {
            progressState.unreadableCount += subErrors.count
            if progressState.unreadable.count < 200 { progressState.unreadable += subErrors }
        }
        cond.unlock()
        if let cb = onFolderComplete {
            for c in completed { cb(c, tree.locked { tree.path(of: c) }) }
        }
        return work
    }
}
