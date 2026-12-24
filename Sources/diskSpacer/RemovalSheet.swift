import SwiftUI
import DiskCore

struct RemovalSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Bindable var removal: Removal
    @State private var confirmFree = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title2.weight(.semibold))
                Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(20)
            Divider()
            ScrollView { LazyVStack(alignment: .leading, spacing: 0) { ForEach(removal.items) { ItemRow(item: $0, phase: removal.phase); Divider().padding(.leading, 44) } } }.frame(height: min(380, CGFloat(removal.items.count) * 64 + 90))
            Divider()
            if removal.phase == .ready, removal.needsAcknowledgement, !removal.allowed.isEmpty {
                Toggle("I have read the warnings and still want to remove these", isOn: $removal.acknowledged).toggleStyle(.checkbox).padding(.horizontal, 20).padding(.top, 14)
            }
            footer.controlSize(.large).padding(20)
        }
        .frame(width: 620)
        .interactiveDismissDisabled(removal.phase == .running)
        .confirmationDialog("Erase \(plural(inTrash.count, "item")) for good?", isPresented: $confirmFree) {
            Button("Erase \(Fmt.bytes(inTrash.reduce(0) { $0 + $1.bytes }))", role: .destructive) { model.free(inTrash, for: removal) }
            Button("Keep in Trash", role: .cancel) {}
        } message: { Text("They cannot be put back afterwards. Other things in your Trash are not touched.") }
    }

    private var inTrash: [Removed] { let ids = Set(removal.removed.map(\.id)); return model.history.filter { ids.contains($0.id) && $0.state == .inTrash } }
    private var needsAccess: Bool { removal.items.contains { if case .skipped(let why) = $0.status { why.contains(Remover.privacyHint) } else { false } } }
    private var skipped: Int { removal.items.filter { if case .skipped = $0.status { true } else { false } }.count }

    private var title: String {
        switch removal.phase {
        case .checking: "Checking \(plural(removal.items.count, "item"))…"
        case .ready: removal.allowed.isEmpty ? "These cannot be removed" : "Move \(plural(removal.allowed.count, "item")) to the Trash?"
        case .running: "Moving to the Trash…"
        case .finished: if let m = removal.message { m } else if removal.freed != nil { "Space freed" } else if removal.removed.isEmpty { "Nothing was moved" } else { "\(Fmt.bytes(removal.removed.reduce(0) { $0 + $1.bytes })) moved to the Trash" }
        }
    }
    private var subtitle: String {
        switch removal.phase {
        case .checking: "Looking for open files, unsaved git work and anything that depends on them."
        case .ready: removal.allowed.isEmpty ? "The reasons are listed below." : "Frees \(Fmt.bytes(removal.reclaim)) once erased. Until then you can put everything back."
        case .running: "Each safe item is checked once more before it moves."
        case .finished:
            if removal.message != nil { "Nothing was lost." }
            else if removal.freed != nil { "\(Fmt.bytes(model.volume.free)) is now free on this Mac." }
            else if removal.removed.isEmpty { "The reasons are listed below." }
            else { "The space is still in use until the items are erased." + (skipped > 0 ? " \(plural(skipped, "item")) stayed where \(skipped == 1 ? "it was" : "they were")." : "") }
        }
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 10) {
            switch removal.phase {
            case .checking: ProgressView().controlSize(.small); Spacer(); Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            case .ready:
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if !removal.allowed.isEmpty { Button("Move to Trash") { model.runRemoval(removal) }.buttonStyle(.borderedProminent).disabled(!removal.canStart) }
            case .running: ProgressView().controlSize(.small); Spacer(); Button(removal.cancelled ? "Stopping…" : "Stop") { removal.cancelled = true }.disabled(removal.cancelled)
            case .finished:
                if needsAccess { Button("Open Privacy Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!) } }
                if !inTrash.isEmpty {
                    Button("Put Everything Back") { model.putBack(inTrash, for: removal) }
                    Spacer()
                    Button("Free the Space Now…") { confirmFree = true }
                    Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                } else { Spacer(); Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
            }
        }
    }

    struct ItemRow: View {
        let item: Removal.Item, phase: Removal.Phase
        var body: some View {
            HStack(alignment: .top, spacing: 10) {
                icon.frame(width: 18).padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text(FS.tilde(FS.parent(item.paths[0]))).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if item.paths.count > 1 { Text("Moves \(item.paths.map { FS.name($0) }.formatted(.list(type: .and))).").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    if case .skipped(let why) = item.status { Text("Left in place: \(why)").font(.callout).foregroundStyle(Theme.caution).fixedSize(horizontal: false, vertical: true) }
                    else if let b = item.assessment?.blocked { Text("Will be left in place: \(b)").font(.callout).foregroundStyle(Theme.caution).fixedSize(horizontal: false, vertical: true) }
                    else if phase == .ready {
                        if item.isProven { Text("Safe. \(item.suggestion?.restore ?? "")").font(.callout).foregroundStyle(Theme.clear).fixedSize(horizontal: false, vertical: true) }
                        ForEach(item.warnings, id: \.self) { w in Text(w).font(.callout).foregroundStyle(Theme.caution).fixedSize(horizontal: false, vertical: true) }
                        ForEach(item.assessment?.notes ?? [], id: \.self) { n in Text(n).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                        if !item.isProven, item.warnings.isEmpty, (item.assessment?.notes ?? []).isEmpty { Text("No open files or git work found. diskSpacer cannot tell whether you still need it.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                }
                Spacer(minLength: 8)
                Text(Fmt.bytes(item.bytes)).monospacedDigit().foregroundStyle(.secondary)
            }.padding(.horizontal, 18).padding(.vertical, 10)
        }
        @ViewBuilder private var icon: some View {
            switch item.status {
            case .working: ProgressView().controlSize(.small)
            case .done: Image(systemName: "checkmark").foregroundStyle(Theme.clear).fontWeight(.bold)
            case .skipped: Image(systemName: "minus.circle").foregroundStyle(Theme.caution)
            case .waiting:
                if item.assessment?.blocked != nil { Image(systemName: "hand.raised.fill").foregroundStyle(Theme.caution) }
                else if item.isProven { Image(systemName: "checkmark").foregroundStyle(Theme.clear).fontWeight(.bold) }
                else if !item.warnings.isEmpty { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.caution) }
                else { Image(systemName: item.isDir ? "folder" : "doc").foregroundStyle(.secondary) }
            }
        }
    }
}

struct RemovedView: View {
    @Environment(AppModel.self) private var model
    @State private var erase: [Removed] = []
    var body: some View {
        let waiting = model.history.filter { $0.state == .inTrash }, past = model.history.filter { $0.state != .inTrash }
        VStack(spacing: 0) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(waiting.isEmpty ? "Nothing waiting in the Trash" : "\(Fmt.bytes(waiting.reduce(0) { $0 + $1.bytes })) waiting in the Trash").font(.title2.weight(.semibold))
                    Text(waiting.isEmpty ? "Things you remove with diskSpacer show up here first." : "Put things back, or erase them to get the space.").foregroundStyle(.secondary)
                }
                Spacer()
                if !waiting.isEmpty { Button("Erase All \(waiting.count)…") { erase = waiting }.controlSize(.large) }
            }.padding(16)
            Divider()
            if model.history.isEmpty { ContentUnavailableView("Nothing removed yet", systemImage: "trash", description: Text("Choose items in Clean up or on the Map.")) }
            else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(waiting) { r in row(r) { Button("Put Back") { model.putBack([r]) }; Button("Erase…") { erase = [r] } } }
                        if !past.isEmpty {
                            HStack { Text("Earlier").font(.headline); Spacer(); Button("Clear List") { model.remover.forgetFinished(); model.history = model.remover.history }.buttonStyle(.plain).foregroundStyle(.secondary) }.padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 4)
                            ForEach(past) { r in
                                row(r) {
                                    if r.state != .putBack, let c = r.restore { Button("Copy Restore Command") { model.copy(c) }.help(c) }
                                    Text(r.state == .putBack ? "Put back" : r.state == .freed ? "Erased" : "No longer in Trash").foregroundStyle(.secondary).font(.callout)
                                }
                            }
                        }
                    }
                }
            }
        }
        .confirmationDialog("Erase \(plural(erase.count, "item")) for good?", isPresented: Binding(get: { !erase.isEmpty }, set: { if !$0 { erase = [] } })) {
            Button("Erase \(Fmt.bytes(erase.reduce(0) { $0 + $1.bytes }))", role: .destructive) { model.free(erase); erase = [] }
            Button("Keep in Trash", role: .cancel) {}
        } message: { Text("They cannot be put back afterwards. Other things in your Trash are not touched.") }
    }
    private func row<B: View>(_ r: Removed, @ViewBuilder _ actions: () -> B) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.label).lineLimit(1).truncationMode(.middle)
                    Text("\(FS.tilde(FS.parent(r.original))), \(r.date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Text(Fmt.bytes(r.bytes)).monospacedDigit().foregroundStyle(.secondary)
                actions()
            }.padding(.horizontal, 16).padding(.vertical, 8)
            Divider().padding(.leading, 16)
        }
    }
}
