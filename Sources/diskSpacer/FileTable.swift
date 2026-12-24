import SwiftUI
import AppKit
import UniformTypeIdentifiers
import DiskCore

@MainActor enum ItemMenu {
    @MainActor final class Target: NSObject {
        weak var model: AppModel?
        @objc func open() { if let m = model, let p = m.selection.first { FS.isRealDir(p) ? m.open(p) : (m.preview = URL(fileURLWithPath: p)) } }
        @objc func look() { if let m = model, let p = m.selection.first { m.preview = URL(fileURLWithPath: p) } }
        @objc func finder() { if let m = model { m.finder(Array(m.selection)) } }
        @objc func copyPath() { if let m = model { m.copy(m.selection.sorted().joined(separator: "\n")) } }
        @objc func show() { if let m = model, let p = m.selection.first { m.reveal(p) } }
        @objc func trash() { if let m = model { m.askToRemove(paths: m.selection) } }
    }
    static let target = Target()
    static func make(_ model: AppModel) -> NSMenu {
        target.model = model
        let m = NSMenu()
        func add(_ t: String, _ s: Selector, _ icon: String) { let i = m.addItem(withTitle: t, action: s, keyEquivalent: ""); i.target = target; i.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
        if model.selection.count == 1, let p = model.selection.first {
            if FS.isRealDir(p) { add("Open", #selector(Target.open), "folder") }
            add("Quick Look", #selector(Target.look), "eye")
            if FS.parent(p) != model.current || model.screen != .map { add("Show in Its Folder", #selector(Target.show), "square.grid.2x2") }
        }
        add("Show in Finder", #selector(Target.finder), "macwindow")
        add("Copy Path", #selector(Target.copyPath), "doc.on.doc")
        m.addItem(.separator())
        add("Move to Trash…", #selector(Target.trash), "trash")
        return m
    }
}

@MainActor func handleItemKey(_ e: NSEvent, _ model: AppModel) -> Bool {
    let cmd = e.modifierFlags.contains(.command)
    switch e.keyCode {
    case 49 where !model.selection.isEmpty: model.preview = model.preview == nil ? URL(fileURLWithPath: model.selection.sorted()[0]) : nil // space
    case 51 where cmd && !model.selection.isEmpty: model.askToRemove(paths: model.selection) // ⌘⌫
    case 36 where !cmd, 125 where cmd: // return, ⌘↓
        guard model.selection.count == 1, let p = model.selection.first else { return false }
        FS.isRealDir(p) ? model.open(p) : (model.preview = URL(fileURLWithPath: p))
    case 126 where cmd: model.goUp() // ⌘↑
    default: return false
    }
    return true
}

/// NSTableView, because it stays smooth with a hundred thousand rows that change while you scroll.
struct FileTable: NSViewRepresentable {
    let model: AppModel
    var showsLocation: Bool

    func makeCoordinator() -> Coordinator { Coordinator(model) }
    func makeNSView(context: Context) -> NSScrollView {
        let t = Table()
        t.model = model
        t.style = .fullWidth; t.rowHeight = 26; t.allowsMultipleSelection = true; t.usesAlternatingRowBackgroundColors = false
        t.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle; t.allowsColumnReordering = false
        t.autosaveName = nil
        t.setAccessibilityLabel("Files and folders")
        for (key, title, width, minW) in [(SortKey.name, "Name", 300.0, 180.0), (.location, "Folder", 230, 120), (.size, "Size", 170, 130), (.clearable, "Safe to clear", 96, 80), (.items, "Files", 78, 56), (.modified, "Modified", 104, 90), (.created, "Created", 104, 90), (.kind, "Kind", 160, 90)] {
            let c = NSTableColumn(identifier: .init(key.rawValue))
            c.title = title; c.width = width; c.minWidth = minW
            c.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: [.name, .kind, .location].contains(key))
            if [.size, .clearable, .items].contains(key) { c.headerCell.alignment = .right }
            t.addTableColumn(c)
        }
        t.tableColumns.first { $0.identifier.rawValue == "modified" }?.headerToolTip = "For folders: the newest change anywhere inside"
        t.sortDescriptors = [NSSortDescriptor(key: model.sort.rawValue, ascending: model.ascending)]
        t.dataSource = context.coordinator; t.delegate = context.coordinator
        t.target = context.coordinator; t.doubleAction = #selector(Coordinator.double)
        let s = NSScrollView()
        s.documentView = t; s.hasVerticalScroller = true; s.drawsBackground = false; t.backgroundColor = .clear
        context.coordinator.table = t
        return s
    }
    func updateNSView(_ v: NSScrollView, context: Context) {
        if let t = context.coordinator.table, context.coordinator.location != showsLocation {
            context.coordinator.location = showsLocation
            for c in t.tableColumns { switch c.identifier.rawValue { case "location": c.isHidden = !showsLocation; case "clearable", "items": c.isHidden = showsLocation; default: break } }
            DispatchQueue.main.async { t.fit() }
        }
        context.coordinator.apply(model.rows, model.selection)
    }

    final class Table: NSTableView {
        weak var model: AppModel?
        /// Gives the name column whatever the others leave, so nothing hides off to the right.
        func fit() {
            guard let w = enclosingScrollView?.contentSize.width, w > 0, let name = tableColumns.first else { return }
            let others = tableColumns.dropFirst().filter { !$0.isHidden }.reduce(0) { $0 + $1.width + intercellSpacing.width }
            let want = max(name.minWidth, w - others - intercellSpacing.width - 6)
            if abs(want - name.width) > 1 { name.width = want }
        }
        override func viewDidEndLiveResize() { super.viewDidEndLiveResize(); fit() }
        override func resize(withOldSuperviewSize s: NSSize) { super.resize(withOldSuperviewSize: s); fit() }
        override func keyDown(with e: NSEvent) { if let m = model, handleItemKey(e, m) { return }; super.keyDown(with: e) }
        override func menu(for e: NSEvent) -> NSMenu? {
            let r = row(at: convert(e.locationInWindow, from: nil))
            guard r >= 0, let m = model else { return nil }
            if !selectedRowIndexes.contains(r) { selectRowIndexes([r], byExtendingSelection: false) }
            return ItemMenu.make(m)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let model: AppModel
        weak var table: Table?
        private var rows: [Row] = []
        private var quiet = false
        var location: Bool?
        init(_ m: AppModel) { model = m }

        func apply(_ new: [Row], _ sel: Set<String>) {
            guard let t = table else { return }
            if new != rows {
                let same = new.count == rows.count && zip(new, rows).allSatisfy { $0.path == $1.path }
                rows = new
                quiet = true
                if same { t.reloadData(forRowIndexes: IndexSet(integersIn: Range(t.rows(in: t.visibleRect)) ?? 0..<0), columnIndexes: IndexSet(integersIn: 0..<t.numberOfColumns)) } else { t.reloadData() }
                quiet = false
            }
            let want = IndexSet(rows.indices.filter { sel.contains(rows[$0].path) })
            if want != t.selectedRowIndexes { quiet = true; t.selectRowIndexes(want, byExtendingSelection: false); quiet = false; if want.count == 1, let f = want.first, !t.rows(in: t.visibleRect).contains(f) { t.scrollRowToVisible(f) } }
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { RowView() }
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func tableViewSelectionDidChange(_ n: Notification) {
            guard !quiet, let t = table else { return }
            let s = Set(t.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].path : nil })
            if s != model.selection { model.selection = s; model.updateSelection() }
        }
        func tableView(_ t: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
            guard let d = t.sortDescriptors.first, let k = d.key.flatMap(SortKey.init) else { return }
            model.sort = k; model.ascending = d.ascending; model.touch()
        }
        @objc func double() {
            guard let t = table, rows.indices.contains(t.clickedRow) else { return }
            let r = rows[t.clickedRow]
            if r.isDir { model.open(r.path, from: model.tiles.first { $0.path == r.path && $0.isDir }?.rect) } else { model.preview = URL(fileURLWithPath: r.path) }
        }

        func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row i: Int) -> NSView? {
            guard let c, let key = SortKey(rawValue: c.identifier.rawValue), rows.indices.contains(i) else { return nil }
            let r = rows[i]
            switch key {
            case .name:
                let v = reuse(t, "name") { NameCell() }
                v.set(r); return v
            case .size:
                let v = reuse(t, "size") { SizeCell() }
                v.set(r); return v
            default:
                let v = reuse(t, "text") { TextCell() }
                let right = key == .items || key == .clearable
                let s: String = switch key {
                case .clearable: r.clearable > 0 ? Fmt.bytes(r.clearable) : ""
                case .items: r.isDir ? Fmt.count(r.items) : ""
                case .modified: When.short(r.modified)
                case .created: When.short(r.created)
                case .kind: r.isDir ? (r.items == 0 ? "Empty" : "Mostly " + r.kind.title.prefix(1).lowercased() + r.kind.title.dropFirst()) : r.kind.title
                case .location: FS.tilde(FS.parent(r.path))
                default: ""
                }
                v.set(s, right: right, color: key == .clearable ? NSColor(Theme.clear) : .secondaryLabelColor, middle: key == .location)
                return v
            }
        }
        private func reuse<V: NSView>(_ t: NSTableView, _ id: String, _ make: () -> V) -> V {
            if let v = t.makeView(withIdentifier: .init(id), owner: nil) as? V { return v }
            let v = make(); v.identifier = .init(id); return v
        }
    }

    /// Selection in the app's blue, quiet enough that sizes and green amounts stay readable.
    final class RowView: NSTableRowView {
        override var isEmphasized: Bool { get { false } set {} }
        override func drawSelection(in dirtyRect: NSRect) {
            NSColor(Theme.action).withAlphaComponent(0.26).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
    }

    final class TextCell: NSTableCellView {
        let label = NSTextField(labelWithString: "")
        init() {
            super.init(frame: .zero)
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label); textField = label
            NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2), label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2), label.centerYAnchor.constraint(equalTo: centerYAnchor)])
        }
        required init?(coder: NSCoder) { fatalError() }
        func set(_ s: String, right: Bool, color: NSColor, middle: Bool) { label.stringValue = s; label.alignment = right ? .right : .left; label.textColor = color; label.lineBreakMode = middle ? .byTruncatingMiddle : .byTruncatingTail; toolTip = middle ? s : nil }
    }

    final class NameCell: NSTableCellView {
        private let icon = NSImageView(), label = NSTextField(labelWithString: ""), note = NSTextField(labelWithString: "")
        private static var icons: [String: NSImage] = [:]
        /// Drawn in the app's own colour, because the system folder follows whatever accent the Mac uses, red included.
        private static let folder: NSImage = {
            let c = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular).applying(.init(paletteColors: [.pair(0x6E99B8, 0x86AFCB)]))
            return NSImage(systemSymbolName: "folder.fill", accessibilityDescription: "Folder")?.withSymbolConfiguration(c) ?? NSWorkspace.shared.icon(for: .folder)
        }()
        init() {
            super.init(frame: .zero)
            label.font = .systemFont(ofSize: 13); label.lineBreakMode = .byTruncatingMiddle
            note.font = .systemFont(ofSize: 11); note.textColor = .secondaryLabelColor
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let s = NSStackView(views: [icon, label, note]); s.spacing = 6; s.translatesAutoresizingMaskIntoConstraints = false
            addSubview(s); textField = label; imageView = icon
            NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 17), icon.heightAnchor.constraint(equalToConstant: 17), s.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                                         s.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2), s.centerYAnchor.constraint(equalTo: centerYAnchor)])
        }
        required init?(coder: NSCoder) { fatalError() }
        func set(_ r: Row) {
            label.stringValue = r.name; toolTip = r.name
            let hidden = r.name.hasPrefix(".")
            label.textColor = hidden ? .secondaryLabelColor : .labelColor
            icon.alphaValue = hidden ? 0.6 : 1
            note.stringValue = r.note ?? (r.mark == .safe ? "Safe to remove" : "")
            note.textColor = r.note == nil && r.mark == .safe ? NSColor(Theme.clear) : .secondaryLabelColor
            let ext = r.isDir ? "/" : (r.name as NSString).pathExtension.lowercased()
            if let i = Self.icons[ext] { icon.image = i } else {
                let i = r.isDir ? Self.folder : NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
                Self.icons[ext] = i; icon.image = i
            }
        }
    }

    final class SizeCell: NSTableCellView {
        private var share = 0.0, kind = Kind.other, safe = false
        private let label = NSTextField(labelWithString: "")
        init() {
            super.init(frame: .zero)
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium); label.alignment = .right; label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label); textField = label
            NSLayoutConstraint.activate([label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2), label.centerYAnchor.constraint(equalTo: centerYAnchor), label.widthAnchor.constraint(equalToConstant: 68)])
        }
        required init?(coder: NSCoder) { fatalError() }
        func set(_ r: Row) { label.stringValue = Fmt.bytes(r.alloc); share = r.share; kind = r.kind; safe = r.mark == .safe; needsDisplay = true }
        override func draw(_ d: NSRect) {
            let w = bounds.width - 78
            guard w > 12 else { return }
            let track = NSRect(x: 2, y: bounds.midY - 3.5, width: w, height: 7)
            NSColor.quaternaryLabelColor.setFill(); NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
            var bar = track; bar.size.width = max(1.5, w * min(1, share))
            Theme.color(kind).setFill(); NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
        }
    }
}
