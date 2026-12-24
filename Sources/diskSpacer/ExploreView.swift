import SwiftUI
import DiskCore

struct ExploreView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let searching = !model.search.trimmingCharacters(in: .whitespaces).isEmpty
        let large = model.screen == .largest
        VStack(spacing: 0) {
            if large && !searching { LargestHeader() } else { FolderHeader(searching: searching) }
            NoAccessBanner()
            if large || searching {
                Divider()
                table(searching || large)
            } else {
                VSplitView {
                    VStack(spacing: 0) {
                        MapView(model: model).clipShape(RoundedRectangle(cornerRadius: 6)).padding(.horizontal, 16)
                            .overlay { if model.folder.alloc == 0 && !model.isScanning { ContentUnavailableView("Nothing here takes up space", systemImage: "square.dashed", description: Text("Go back, or choose another folder.")) } }
                        Legend().padding(.horizontal, 16).padding(.vertical, 9)
                    }.frame(minHeight: 200, idealHeight: 400, maxHeight: .infinity)
                    table(false).frame(minHeight: 130, idealHeight: 270, maxHeight: .infinity)
                }
            }
            if !model.selection.isEmpty { SelectionBar() }
        }
        .animation(.easeOut(duration: 0.16), value: model.selection.isEmpty)
    }
    private func table(_ location: Bool) -> some View {
        FileTable(model: model, showsLocation: location)
            .overlay {
                if model.rows.isEmpty, location, !model.isScanning {
                    if model.screen == .largest && model.search.isEmpty { ContentUnavailableView("No files match", systemImage: "line.3.horizontal.decrease.circle", description: Text("Only files over 1 MB are listed. Try another kind or age.")) }
                    else { ContentUnavailableView.search(text: model.search) }
                }
            }
    }
}

struct SearchBox: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find by name", text: $model.search).textFieldStyle(.plain).onChange(of: model.search) { model.selection = []; model.touch() }.onExitCommand { model.search = "" }
            if !model.search.isEmpty { Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search") }
        }
        .padding(.horizontal, 9).frame(width: 210, height: 28).background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
    }
}

struct FolderHeader: View {
    @Environment(AppModel.self) private var model
    var searching: Bool
    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Crumbs()
                if searching { Text("\(model.rows.count >= 1000 ? "First 1,000" : Fmt.count(model.rows.count)) matches in \(FS.name(model.root))").font(.title3) }
                else {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(Fmt.bytes(model.folder.alloc)).font(Theme.number(28)).contentTransition(.numericText())
                        Text("\(plural(model.folder.files, "file")) in \(plural(model.folder.folders, "folder"))").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            Spacer(minLength: 12)
            if model.folder.clearable > 0, !searching {
                Button { model.screen = .cleanup; model.selection = []; model.touch() } label: {
                    HStack(spacing: 7) { HatchSwatch(); Text("\(Fmt.bytes(model.folder.clearable)) safe to clear in here").monospacedDigit() }
                }.buttonStyle(.plain).foregroundStyle(Theme.clear).fontWeight(.medium).padding(.bottom, 6).help("Open Clean up")
            }
            SearchBox().padding(.bottom, 2)
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 10)
    }
}

struct Crumbs: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let root = model.root, rel = model.current.dropFirst(root.count).split(separator: "/").map(String.init)
        let all: [(String, String)] = [(root == FS.home ? "Home" : root == "/" ? "Macintosh HD" : FS.name(root), root)] + rel.indices.map { i in (rel[i], FileTree.join(root, rel[0...i].joined(separator: "/"))) }
        let shown = all.count > 6 ? [all[0]] + [("…", all[all.count - 5].1)] + all.suffix(4) : all
        HStack(spacing: 4) {
            ForEach(Array(shown.enumerated()), id: \.offset) { i, c in
                if i > 0 { Image(systemName: "chevron.compact.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true) }
                if c.1 == model.current { Text(c.0).fontWeight(.semibold).lineLimit(1).truncationMode(.middle) }
                else { Button(c.0) { model.open(c.1) }.buttonStyle(.plain).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(FS.tilde(c.1)) }
            }
        }.font(.callout)
    }
}

struct Legend: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let k = model.folder.kinds
        let list = Kind.allCases.filter { k[Int($0.rawValue)] > 0 }.sorted { k[Int($0.rawValue)] > k[Int($1.rawValue)] }
        ViewThatFits(in: .horizontal) {
            // Written out one by one: ViewThatFits aborts the app if a ForEach gives it two children with the same id.
            line(list, k)
            line(Array(list.prefix(8)), k)
            line(Array(list.prefix(6)), k)
            line(Array(list.prefix(5)), k)
            line(Array(list.prefix(4)), k)
            line(Array(list.prefix(2)), k)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func line(_ l: [Kind], _ k: KindTotals) -> some View {
        HStack(spacing: 14) {
            if model.folder.clearable > 0 { HStack(spacing: 5) { HatchSwatch(); Text("Safe to clear") } }
            ForEach(l, id: \.self) { x in
                HStack(spacing: 5) { KindSwatch(kind: x); Text(x.title); Text(Fmt.bytes(k[Int(x.rawValue)])).foregroundStyle(.secondary).monospacedDigit() }.accessibilityElement(children: .combine)
            }
        }.font(.caption).fixedSize()
    }
}

struct LargestHeader: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Largest files in \(FS.name(model.root))").font(.title2.weight(.semibold))
                Text(model.rows.isEmpty ? " " : "\(model.rows.count == 500 ? "Top 500" : plural(model.rows.count, "file")), \(Fmt.bytes(model.rows.reduce(0) { $0 + $1.alloc })) together").foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            Picker("Kind", selection: $model.kindFilter) { Text("Any kind").tag(Kind?.none); Divider(); ForEach(Kind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) } }.labelsHidden().fixedSize()
            Picker("Age", selection: $model.ageFilter) { Text("Any age").tag(0); Text("Unchanged for 1 month").tag(30); Text("Unchanged for 6 months").tag(182); Text("Unchanged for a year").tag(365) }.labelsHidden().fixedSize()
            SearchBox()
        }
        .onChange(of: model.kindFilter) { model.selection = []; model.touch() }.onChange(of: model.ageFilter) { model.selection = []; model.touch() }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}

struct NoAccessBanner: View {
    @Environment(AppModel.self) private var model
    @State private var hidden = false
    var body: some View {
        let n = model.progress.unreadableCount
        if n > 0, model.progress.finished, !hidden {
            HStack(spacing: 10) {
                Image(systemName: "lock").foregroundStyle(Theme.caution)
                Text("macOS kept \(plural(n, "folder")) closed, so \(n == 1 ? "it is" : "they are") missing from the totals. Turn on Full Disk Access for diskSpacer, then scan again.").fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Open Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!) }
                Button("Hide") { hidden = true }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .font(.callout).padding(.horizontal, 12).padding(.vertical, 8).background(Theme.caution.opacity(0.1), in: RoundedRectangle(cornerRadius: 8)).padding(.horizontal, 16).padding(.bottom, 10)
            .help(model.progress.unreadable.prefix(12).map(FS.tilde).joined(separator: "\n"))
        }
    }
}

struct SelectionBar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let one = model.selection.count == 1 ? model.selection.first : nil
        BottomBar {
            VStack(alignment: .leading, spacing: 1) {
                Text(one.map(FS.name) ?? "\(model.selection.count) items selected").fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Text(one.map { FS.tilde(FS.parent($0)) } ?? "Hold ⌘ to add or take away items").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 20)
            VStack(alignment: .trailing, spacing: 1) {
                Text("Frees \(Fmt.bytes(model.selectionReclaim))").fontWeight(.semibold).monospacedDigit()
                Text("once the Trash is emptied").font(.caption).foregroundStyle(.secondary)
            }.help("The space you really get back. Files that share their storage with copies elsewhere only count when every copy goes.")
            Button("Show in Finder") { model.finder(Array(model.selection)) }
            Button("Move to Trash…") { model.askToRemove(paths: model.selection) }.buttonStyle(.borderedProminent)
        }
    }
}

struct BottomBar<C: View>: View {
    @ViewBuilder var content: C
    var body: some View {
        VStack(spacing: 0) { Divider(); HStack(spacing: 12) { content }.controlSize(.large).padding(.horizontal, 16).padding(.vertical, 10) }.background(.bar)
    }
}
