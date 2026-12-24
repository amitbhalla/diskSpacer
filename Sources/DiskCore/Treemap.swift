import Foundation
import CoreGraphics

public struct Tile: Sendable {
    public var rect: CGRect
    public var path: String
    public var name: String
    public var alloc: Int64
    public var kind: Kind
    public var isDir: Bool
    /// A folder drawn as a frame with its contents inside, rather than as one solid block.
    public var isFrame: Bool
    public var hasHeader: Bool
    public var mark: Mark
    public var depth: Int
    /// Stands for many files too small to draw one by one.
    public var isRest: Bool
}

public enum Treemap {
    static let header: CGFloat = 17
    static let minArea: CGFloat = 36

    /// Squarified, nested layout. Only things big enough to see are visited, so cost depends on the window, not the disk.
    public static func layout(tree: FileTree, node: DirNode, path: String, in rect: CGRect, maxDepth: Int = 7) -> [Tile] {
        var out: [Tile] = []
        tree.locked { place(node, path, rect, 0, maxDepth, inherited(node), &out) }
        return out
    }

    private static func inherited(_ n: DirNode) -> Mark {
        var p: DirNode? = n
        while let q = p { if q.mark == .safe { return .safe }; p = q.parent }
        return .none
    }

    private enum Item { case dir(DirNode), file(Int), rest(Int) }

    private static func place(_ node: DirNode, _ path: String, _ rect: CGRect, _ depth: Int, _ maxDepth: Int, _ mark: Mark, _ out: inout [Tile]) {
        guard node.alloc > 0, rect.width > 2, rect.height > 2 else { return }
        let scale = rect.width * rect.height / CGFloat(node.alloc)
        let cut = Int64((minArea / scale).rounded(.up))
        var items: [(Int64, Item)] = []
        var rest: Int64 = 0, restCount = 0
        for d in node.dirs { if d.alloc >= cut { items.append((d.alloc, .dir(d))) } else { rest += d.alloc; restCount += 1 } }
        for (i, f) in node.files.enumerated() { if f.alloc >= cut { items.append((f.alloc, .file(i))) } else { rest += f.alloc; restCount += 1 } }
        items.sort { $0.0 > $1.0 }
        if rest > 0 { items.append((rest, .rest(restCount))) }
        let rects = squarify(items.map { CGFloat($0.0) }, rect)
        for (k, (size, item)) in items.enumerated() {
            let r = rects[k]
            switch item {
            case .rest(let n):
                out.append(Tile(rect: r, path: path, name: "\(Fmt.count(n)) smaller items", alloc: size, kind: node.dominantKind, isDir: false, isFrame: false, hasHeader: false, mark: mark, depth: depth, isRest: true))
            case .file(let i):
                let f = node.files[i]
                out.append(Tile(rect: r, path: FileTree.join(path, f.name), name: f.name, alloc: f.alloc, kind: f.kind, isDir: false, isFrame: false, hasHeader: false, mark: mark, depth: depth, isRest: false))
            case .dir(let d):
                let m = mark == .safe ? .safe : d.mark
                let p = FileTree.join(path, d.name)
                // a/b/c with nothing else in a and b becomes one frame instead of three nested ones.
                var inner = d, innerPath = p, label = d.name
                while inner.dirs.count >= 1, let only = inner.dirs.max(by: { $0.alloc < $1.alloc }), only.alloc * 100 >= inner.alloc * 97, only.mark == inner.mark || m == .safe {
                    inner = only; innerPath = FileTree.join(innerPath, only.name); label += "/" + only.name
                }
                let frame = depth < maxDepth && r.width > 34 && r.height > 30 && !(d.dirs.isEmpty && d.files.isEmpty)
                let head = frame && r.width > 58 && r.height > 46
                out.append(Tile(rect: r, path: p, name: label, alloc: d.alloc, kind: d.dominantKind, isDir: true, isFrame: frame, hasHeader: head, mark: m, depth: depth, isRest: false))
                if frame {
                    let pad: CGFloat = depth == 0 ? 4 : 3
                    let top = head ? header : pad
                    place(inner, innerPath, CGRect(x: r.minX + pad, y: r.minY + top, width: r.width - pad * 2, height: r.height - top - pad), depth + 1, maxDepth, m, &out)
                }
            }
        }
    }

    public static func sample(_ w: [CGFloat], _ r: CGRect) -> [CGRect] { squarify(w, r) }

    /// Bruls, Huizing & van Wijk: rows of rectangles kept as square as possible. Weights must be sorted, largest first.
    static func squarify(_ weights: [CGFloat], _ bounds: CGRect) -> [CGRect] {
        var out: [CGRect] = []
        out.reserveCapacity(weights.count)
        let total = weights.reduce(0, +)
        guard total > 0 else { return weights.map { _ in .zero } }
        let k = bounds.width * bounds.height / total
        var free = bounds, i = 0
        while i < weights.count {
            let side = max(min(free.width, free.height), 0.001)
            var sum: CGFloat = 0, best = CGFloat.infinity, j = i
            let first = weights[i] * k
            while j < weights.count {
                let a = weights[j] * k, s = sum + a
                let worst = max(side * side * first / (s * s), s * s / (side * side * a))
                if worst > best { break }
                best = worst; sum = s; j += 1
            }
            let thick = sum / side
            var at: CGFloat = 0
            for n in i..<j {
                let len = weights[n] * k / max(thick, 0.0001)
                out.append(free.width >= free.height
                    ? CGRect(x: free.minX, y: free.minY + at, width: thick, height: len)
                    : CGRect(x: free.minX + at, y: free.minY, width: len, height: thick))
                at += len
            }
            if free.width >= free.height { free.origin.x += thick; free.size.width = max(0, free.width - thick) }
            else { free.origin.y += thick; free.size.height = max(0, free.height - thick) }
            i = j
        }
        return out
    }
}
