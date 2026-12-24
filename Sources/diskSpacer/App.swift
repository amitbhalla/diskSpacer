import SwiftUI
import DiskCore
import QuickLook

@main struct DiskSpacerApp: App {
    @State private var model = AppModel()
    /// A scan is never restored, so there is no window state worth keeping, nor worth asking about after a crash.
    init() { UserDefaults.standard.set(true, forKey: "ApplePersistenceIgnoreState") }
    var body: some Scene {
        Window("diskSpacer", id: "main") {
            MainView().environment(model).tint(Theme.action)
                .frame(minWidth: 1000, minHeight: 640)
                .onAppear {
                    // `diskSpacer --scan <folder> [--screen cleanup|largest]` opens straight into a folder.
                    let a = CommandLine.arguments
                    if let i = a.firstIndex(of: "--scan"), i + 1 < a.count { model.remembersFolders = !a.contains("--no-recents"); model.scan(a[i + 1]) }
                    if let i = a.firstIndex(of: "--screen"), i + 1 < a.count { model.screen = a[i + 1] == "cleanup" ? .cleanup : a[i + 1] == "largest" ? .largest : .map }
                }
        }
        .restorationBehavior(.disabled)
        .defaultSize(width: 1280, height: 840)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Scan Folder…") { model.chooseFolder() }.keyboardShortcut("o")
                Button("Scan Again") { model.rescan() }.keyboardShortcut("r").disabled(model.session == nil)
                Button("Stop Scanning") { model.stop() }.keyboardShortcut(".").disabled(!model.isScanning)
            }
            CommandMenu("Go") {
                Button("Back") { model.goBack() }.keyboardShortcut("[").disabled(!model.canGoBack)
                Button("Forward") { model.goForward() }.keyboardShortcut("]").disabled(!model.canGoForward)
                Button("Enclosing Folder") { model.goUp() }.keyboardShortcut(.upArrow).disabled(!model.canGoUp)
                Divider()
                ForEach(Array(Screen.allCases.enumerated()), id: \.1) { i, s in
                    Button(s.rawValue) { model.showRemoved = false; model.screen = s; model.touch() }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)"))).disabled(model.session == nil)
                }
                Button("Removed") { model.showRemoved = true; model.refreshHistory() }.keyboardShortcut("4")
            }
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var dropping = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 280)
        } detail: {
            Group {
                if model.showRemoved { RemovedView() }
                else if model.session == nil { Welcome() }
                else if model.screen == .cleanup { CleanupView() }
                else { ExploreView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar { if model.session != nil { tools } }
            .navigationTitle(model.showRemoved ? "Removed" : "diskSpacer")
            .navigationSubtitle(model.showRemoved || model.session == nil ? "" : status)
        }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 12).stroke(Theme.action, lineWidth: 4).padding(4).allowsHitTesting(false) } }
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first(where: { FS.isRealDir($0.path) }) else { return false }
            model.scan(u.path); return true
        } isTargeted: { dropping = $0 }
        .sheet(item: $model.removal) { RemovalSheet(removal: $0) }
        .alert(model.notice?.title ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }), presenting: model.notice) { _ in Button("OK") {} } message: { Text($0.text) }
        .quickLookPreview($model.preview)
    }

    private var status: String {
        let p = model.progress
        if !p.finished { return "Scanning… \(Fmt.count(p.files)) files, \(Fmt.bytes(p.bytes))" }
        if model.analysing { return "Checking what is safe to remove…" }
        return (p.cancelled ? "Stopped early. " : "") + "\(Fmt.count(p.files)) files in \(p.seconds < 1 ? "under a second" : "\(Int(p.seconds.rounded())) seconds")"
    }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        @Bindable var model = model
        ToolbarItemGroup(placement: .navigation) {
            Button("Back", systemImage: "chevron.left") { model.goBack() }.disabled(!model.canGoBack).help("Back (⌘[)")
            Button("Forward", systemImage: "chevron.right") { model.goForward() }.disabled(!model.canGoForward).help("Forward (⌘])")
        }
        ToolbarItem(placement: .principal) {
            Picker("View", selection: Binding(get: { model.showRemoved ? nil : model.screen }, set: { if let s = $0 { model.showRemoved = false; model.screen = s; model.selection = []; model.touch() } })) {
                ForEach(Screen.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }.pickerStyle(.segmented).labelsHidden()
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.isScanning { Button("Stop", systemImage: "stop.fill") { model.stop() }.help("Stop scanning (⌘.)") }
            else { Button("Scan Again", systemImage: "arrow.clockwise") { model.rescan() }.help("Scan this folder again (⌘R)") }
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    private struct Place: Hashable { let name: String, icon: String, path: String }
    private var places: [Place] {
        [Place(name: "Home", icon: "house", path: FS.home)] + [("Downloads", "arrow.down.circle"), ("Documents", "doc"), ("Desktop", "menubar.dock.rectangle"), ("Movies", "film")]
            .map { Place(name: $0.0, icon: $0.1, path: FS.home + "/" + $0.0) }
    }
    var body: some View {
        List {
            Section("Scan") {
                ForEach(places, id: \.self) { p in row(p.name, p.icon, on: !model.showRemoved && model.root == p.path) { model.scan(p.path) }.help("Scan \(FS.tilde(p.path))") }
                row("Choose Folder…", "folder.badge.plus", on: false) { model.chooseFolder() }
            }
            let known = Set(places.map(\.path)), recent = model.recents.filter { !known.contains($0) }
            if !recent.isEmpty {
                Section("Recent") { ForEach(recent, id: \.self) { p in row(FS.name(p), "folder", on: !model.showRemoved && model.root == p) { model.scan(p) }.help("Scan \(FS.tilde(p))") } }
            }
            Section("Afterwards") {
                let waiting = model.history.filter { $0.state == .inTrash }
                row("Removed", "trash", on: model.showRemoved, badge: waiting.isEmpty ? nil : Fmt.bytes(waiting.reduce(0) { $0 + $1.bytes })) { model.showRemoved = true; model.refreshHistory() }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { DiskGauge().padding(14) }
    }

    private func row(_ t: String, _ icon: String, on: Bool, badge: String? = nil, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            HStack {
                Label { Text(t) } icon: { Image(systemName: icon).foregroundStyle(on ? AnyShapeStyle(Theme.action) : AnyShapeStyle(.secondary)) }.lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if let badge { Text(badge).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fontWeight(on ? .semibold : .regular)
        .listRowBackground(on ? RoundedRectangle(cornerRadius: 7).fill(.quaternary).padding(.horizontal, 8) : nil)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The disk as a scale bar: used, clearable, free.
struct DiskGauge: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let v = model.volume, used = Double(v.total - v.free) / Double(max(v.total, 1)), clear = Double(model.safeTotal) / Double(max(v.total, 1))
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.quaternary)
                    Rectangle().fill(Color(nsColor: Theme.color(.app))).frame(width: g.size.width * used)
                    Hatch(gap: 4).stroke(Color(nsColor: Theme.ink), lineWidth: 1.2).background(Color(nsColor: Theme.color(.dependency)))
                        .frame(width: g.size.width * min(clear, used)).clipped().offset(x: g.size.width * max(0, used - clear))
                }.clipShape(RoundedRectangle(cornerRadius: 3))
            }.frame(height: 10)
            Text("\(Fmt.bytes(v.free)) free of \(Fmt.bytes(v.total))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            if model.safeTotal > 0 { Text("\(Fmt.bytes(model.safeTotal)) safe to clear").font(.caption).monospacedDigit().foregroundStyle(Theme.clear) }
        }
        .accessibilityElement(children: .combine)
    }
}

struct Welcome: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Fmt.bytes(model.volume.free)).font(Theme.number(54))
            Text("free on this Mac, out of \(Fmt.bytes(model.volume.total)).").font(.title2).foregroundStyle(.secondary)
            Text("Pick a folder to see what fills it. diskSpacer only reads while it scans, and nothing is removed until you say so.")
                .font(.body).foregroundStyle(.secondary).frame(maxWidth: 440, alignment: .leading).padding(.top, 22)
            HStack(spacing: 10) {
                Button { model.scan(FS.home) } label: { Text("Scan Home Folder").padding(.horizontal, 6) }.buttonStyle(.borderedProminent)
                Button { model.chooseFolder() } label: { Text("Choose Folder…").padding(.horizontal, 6) }
            }.controlSize(.extraLarge).padding(.top, 24)
            Text("You can also drop a folder anywhere on this window.").font(.callout).foregroundStyle(.tertiary).padding(.top, 12)
        }
        .padding(60).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(alignment: .trailing) { SurveySheet().frame(width: 420).opacity(0.9).mask(LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .center)).accessibilityHidden(true) }
        .clipped()
    }
}

/// An empty survey sheet: the map's own vocabulary, before there is anything to map.
struct SurveySheet: View {
    var body: some View {
        Canvas { c, s in
            let w: [CGFloat] = [34, 21, 13, 11, 8, 6, 5, 4, 3, 2, 2, 1]
            let kinds: [Kind] = [.dependency, .video, .build, .image, .git, .code, .audio, .data, .document, .archive, .app, .other]
            let rects = Treemap.sample(w, CGRect(origin: .zero, size: s))
            for (i, r) in rects.enumerated() {
                let p = Path(roundedRect: r.insetBy(dx: 1.5, dy: 1.5), cornerRadius: 3)
                c.fill(p, with: .color(Color(nsColor: Theme.color(kinds[i])).opacity(0.85)))
                if i == 0 || i == 2 { var h = c; h.clip(to: p); h.translateBy(x: r.minX, y: r.minY); h.stroke(Hatch(gap: 8).path(in: CGRect(origin: .zero, size: r.size)), with: .color(Color(nsColor: Theme.ink).opacity(0.4)), lineWidth: 1.4) }
            }
        }
    }
}
