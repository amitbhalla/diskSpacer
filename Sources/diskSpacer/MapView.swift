import SwiftUI
import AppKit
import DiskCore

/// The land-use map: every rectangle is a file or folder, its area is its size, its colour is its kind,
/// and hatching marks what can be cleared without risk.
struct MapView: NSViewRepresentable {
    let model: AppModel
    func makeNSView(context: Context) -> MapCanvas { MapCanvas(model: model) }
    func updateNSView(_ v: MapCanvas, context: Context) {
        v.show(tiles: model.tiles, path: model.tilesFor, selection: model.selection, zoom: model.zoomFrom)
    }
}

final class MapCanvas: NSView {
    let model: AppModel
    private var tiles: [Tile] = []
    private var shown = ""
    private var selection: Set<String> = []
    private var hover: Int?
    private let overlay = Overlay()
    private let tip = TipView()

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay); addSubview(tip)
        tip.isHidden = true
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Map of the current folder")
        setAccessibilityHelp("The table below lists the same items.")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        overlay.frame = bounds
        guard s != model.mapSize else { return }
        DispatchQueue.main.async { [model] in if model.mapSize != s { model.mapSize = s; model.touch() } }
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true; overlay.needsDisplay = true }

    func show(tiles t: [Tile], path: String, selection s: Set<String>, zoom: CGRect?) {
        let moved = path != shown && !shown.isEmpty
        if moved, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let old = snapshot() { animate(old, from: zoom) }
        tiles = t; shown = path; selection = s
        if moved { hover = nil; tip.isHidden = true }
        if let h = hover, h >= t.count { hover = nil; tip.isHidden = true }
        needsDisplay = true
        refreshOverlay()
    }

    /// Opening a folder: its rectangle grows to fill the map, so you keep your bearings.
    private func snapshot() -> CGImage? {
        guard bounds.width > 1, let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep); return rep.cgImage
    }
    private func animate(_ image: CGImage, from r: CGRect?) {
        let l = CALayer(); l.contents = image; l.frame = bounds; l.zPosition = 5
        layer?.addSublayer(l)
        CATransaction.begin()
        CATransaction.setCompletionBlock { l.removeFromSuperlayer() }
        CATransaction.setAnimationDuration(0.26)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1))
        if let r, r.width > 4, r.height > 4 {
            let sx = bounds.width / r.width, sy = bounds.height / r.height
            let a = CABasicAnimation(keyPath: "transform")
            let dx = (bounds.midX - r.midX) * sx, dy = (r.midY - bounds.midY) * sy * (isFlipped ? -1 : 1)
            a.toValue = CATransform3DConcat(CATransform3DMakeScale(sx, sy, 1), CATransform3DMakeTranslation(dx, dy, 0))
            l.add(a, forKey: "zoom")
        }
        let f = CABasicAnimation(keyPath: "opacity"); f.fromValue = 1; f.toValue = 0
        l.add(f, forKey: "fade"); l.opacity = 0
        CATransaction.commit()
    }

    // MARK: Drawing

    override func draw(_ dirty: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            c.setFillColor(Theme.paper.cgColor); c.fill(bounds)
            let colors = Kind.allCases.map { Theme.color($0).cgColor }
            let frames = Theme.frame.map(\.cgColor)
            let ink = Theme.ink
            var hatch: [CGRect] = []
            for t in tiles {
                let r = t.rect.insetBy(dx: 0.5, dy: 0.5)
                guard r.width > 0.5, r.height > 0.5 else { continue }
                if t.isFrame { c.setFillColor(frames[min(t.depth, 2)]) } else { c.setFillColor(colors[Int(t.kind.rawValue)]) }
                if r.width > 9 && r.height > 9 { c.addPath(CGPath(roundedRect: r, cornerWidth: 2, cornerHeight: 2, transform: nil)); c.fillPath() } else { c.fill(r) }
                if t.mark == .safe, !t.isFrame { hatch.append(r) }
            }
            // One hatch pattern runs through all clearable parcels, like on a survey sheet.
            c.saveGState()
            let area = CGMutablePath(); for r in hatch { area.addRect(r) }
            if !hatch.isEmpty {
                c.addPath(area); c.clip()
                c.setStrokeColor(NSColor(hex: 0x11181A).withAlphaComponent(0.42).cgColor); c.setLineWidth(1.2)
                var x = -bounds.height
                while x < bounds.width { c.move(to: CGPoint(x: x, y: bounds.height)); c.addLine(to: CGPoint(x: x + bounds.height, y: 0)); x += 7 }
                c.strokePath()
            }
            c.restoreGState()
            label(ink)
        }
    }

    private func label(_ ink: NSColor) {
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        let head = NSFont.systemFont(ofSize: 11, weight: .semibold, width: .condensed), body = NSFont.systemFont(ofSize: 11, weight: .regular, width: .condensed)
        for t in tiles where t.hasHeader || (!t.isFrame && t.rect.width > 56 && t.rect.height > 17) {
            let r = t.rect.insetBy(dx: 5, dy: t.hasHeader ? 2 : 3)
            let col: NSColor = t.isFrame ? ink : contrast(t.kind)
            let s = NSMutableAttributedString(string: t.name, attributes: [.font: t.hasHeader ? head : body, .foregroundColor: col, .paragraphStyle: para])
            if t.rect.width > 120 { s.append(NSAttributedString(string: "  " + Fmt.bytes(t.alloc), attributes: [.font: body, .foregroundColor: col.withAlphaComponent(0.8), .paragraphStyle: para])) }
            let box = CGRect(x: r.minX, y: r.minY, width: r.width, height: 14)
            if t.mark == .safe, !t.isFrame {
                // Keep words readable on hatching.
                let w = min(s.size().width + 6, r.width + 4)
                Theme.color(t.kind).setFill()
                NSBezierPath(roundedRect: CGRect(x: box.minX - 3, y: box.minY, width: w, height: 14), xRadius: 2, yRadius: 2).fill()
            }
            s.draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
    private func contrast(_ k: Kind) -> NSColor {
        guard let c = Theme.color(k).usingColorSpace(.sRGB) else { return .white }
        func lin(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let l = 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
        return l > 0.179 ? NSColor(hex: 0x11181A) : .white
    }

    private func refreshOverlay() {
        overlay.hover = hover.map { tiles[$0].rect }
        overlay.selected = tiles.filter { !$0.isRest && selection.contains($0.path) }.map(\.rect)
        overlay.needsDisplay = true
    }

    // MARK: Mouse

    private func tile(_ e: NSEvent) -> Int? {
        let p = convert(e.locationInWindow, from: nil)
        return tiles.lastIndex { $0.rect.contains(p) }
    }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) {
        let i = tile(e)
        if i != hover { hover = i; refreshOverlay() }
        guard let i else { tip.isHidden = true; return }
        let t = tiles[i]
        let rel = t.path.dropFirst(shown.count).drop { $0 == "/" }
        var second = "\(Fmt.bytes(t.alloc))   \(t.isDir ? "Mostly " + t.kind.title.lowercased() : t.kind.title)"
        if t.mark == .safe, !t.isFrame { second += "   Safe to remove" }
        tip.set(t.isRest ? t.name : String(rel), second)
        let p = convert(e.locationInWindow, from: nil), s = tip.frame.size
        tip.setFrameOrigin(CGPoint(x: min(max(4, p.x + 14), bounds.width - s.width - 4), y: p.y + 18 + s.height > bounds.height ? p.y - s.height - 10 : p.y + 18))
        tip.isHidden = false
    }
    override func mouseExited(with e: NSEvent) { hover = nil; tip.isHidden = true; refreshOverlay() }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard let i = tile(e) else { model.selection = []; model.updateSelection(); return }
        let t = tiles[i]
        if e.clickCount == 2 {
            tip.isHidden = true
            // Double-click steps one level in, towards what was clicked.
            let rel = t.path.dropFirst(model.current.count).split(separator: "/")
            if let first = rel.first {
                let dir = FileTree.join(model.current, String(first))
                let r = tiles.first { $0.path == dir && $0.isDir && !$0.isRest }
                if let r { model.open(dir, from: r.rect) } else if !t.isRest { model.preview = URL(fileURLWithPath: t.path) }
            }
            return
        }
        if t.isRest { model.selection = []; model.updateSelection(); return }
        if e.modifierFlags.contains(.command) || e.modifierFlags.contains(.shift) {
            if model.selection.contains(t.path) { model.selection.remove(t.path) } else { model.selection.insert(t.path) }
        } else { model.selection = [t.path] }
        model.updateSelection()
    }
    override func menu(for e: NSEvent) -> NSMenu? {
        guard let i = tile(e), !tiles[i].isRest else { return nil }
        if !model.selection.contains(tiles[i].path) { model.selection = [tiles[i].path]; model.updateSelection() }
        return ItemMenu.make(model)
    }
    override func keyDown(with e: NSEvent) { if !handleItemKey(e, model) { super.keyDown(with: e) } }

    final class Overlay: NSView {
        var hover: CGRect?, selected: [CGRect] = []
        override var isFlipped: Bool { true }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
        override func draw(_ d: NSRect) {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                if let h = hover { Theme.ink.withAlphaComponent(0.75).setStroke(); let p = NSBezierPath(roundedRect: h.insetBy(dx: 1, dy: 1), xRadius: 2, yRadius: 2); p.lineWidth = 1.5; p.stroke() }
                for s in selected {
                    NSColor.white.setStroke(); let o = NSBezierPath(roundedRect: s.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3); o.lineWidth = 5; o.stroke()
                    NSColor(Theme.action).setStroke(); let p = NSBezierPath(roundedRect: s.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3); p.lineWidth = 3; p.stroke()
                }
            }
        }
    }

    final class TipView: NSVisualEffectView {
        private let a = NSTextField(labelWithString: ""), b = NSTextField(labelWithString: "")
        init() {
            super.init(frame: .zero)
            material = .toolTip; state = .active; wantsLayer = true; layer?.cornerRadius = 6; layer?.zPosition = 10
            a.font = .systemFont(ofSize: 12, weight: .medium); a.lineBreakMode = .byTruncatingMiddle
            b.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); b.textColor = .secondaryLabelColor
            addSubview(a); addSubview(b)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
        func set(_ x: String, _ y: String) {
            a.stringValue = x; b.stringValue = y
            let w = min(420, max(a.intrinsicContentSize.width, b.intrinsicContentSize.width)) + 18
            setFrameSize(CGSize(width: w, height: 40))
            a.frame = CGRect(x: 9, y: 20, width: w - 18, height: 16); b.frame = CGRect(x: 9, y: 5, width: w - 18, height: 14)
        }
    }
}
