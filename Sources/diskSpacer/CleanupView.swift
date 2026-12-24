import SwiftUI
import DiskCore

struct CleanupView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        let safe = model.visible(.safe), review = model.visible(.review)
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(Fmt.bytes(model.safeTotal)).font(Theme.number(28)).foregroundStyle(Theme.clear).contentTransition(.numericText())
                        Text("is safe to remove").font(.title3)
                    }
                    Text(model.analysing ? "Still looking. More may turn up." : "Every item below can be downloaded or built again. The rest needs your judgement.").foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Projects", selection: $model.idleDays) {
                    Text("All projects").tag(0); Text("Untouched for 1 month").tag(30); Text("Untouched for 3 months").tag(91); Text("Untouched for 6 months").tag(182)
                }.labelsHidden().fixedSize().help("Show only things whose project you have not worked on for a while")
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 12)
            NoAccessBanner()
            Divider()
            if safe.isEmpty && review.isEmpty {
                if model.analysing { VStack(spacing: 10) { ProgressView(); Text("Checking folders…").foregroundStyle(.secondary) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
                else { ContentUnavailableView(model.idleDays > 0 ? "Nothing that old" : "Nothing to clean up here", systemImage: "checkmark.circle", description: Text(model.idleDays > 0 ? "Choose “All projects” to see everything." : "No caches, installed packages or build files over 1 MB were found. Your home folder may hold more.")) }
            } else {
                HStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                            TierBlock(tier: .safe, items: safe)
                            TierBlock(tier: .review, items: review)
                        }.padding(.bottom, 20)
                    }.frame(minWidth: 460)
                    Divider()
                    Detail().frame(width: 350)
                }
            }
            if !model.picked.isEmpty {
                let chosen = model.suggestions.filter { model.picked.contains($0.id) }, risky = chosen.filter { $0.tier == .review }.count
                BottomBar {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(plural(chosen.count, "item")) chosen").fontWeight(.semibold)
                        Text(risky == 0 ? "All of them can be recreated" : "\(risky) of them need\(risky == 1 ? "s" : "") your judgement").font(.caption).foregroundStyle(risky == 0 ? Theme.clear : Theme.caution)
                    }
                    Button("Clear Choice") { model.picked = []; model.updatePicked() }.buttonStyle(.plain).foregroundStyle(.secondary)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) { Text("Frees \(Fmt.bytes(model.pickedReclaim))").fontWeight(.semibold).monospacedDigit(); Text("once the Trash is emptied").font(.caption).foregroundStyle(.secondary) }
                    Button("Move to Trash…") { model.askToRemovePicked() }.buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

struct TierBlock: View {
    @Environment(AppModel.self) private var model
    let tier: Tier, items: [Suggestion]
    var body: some View {
        if !items.isEmpty {
            let pickable = items.filter { $0.action == .trash }.map(\.id), all = !pickable.isEmpty && Set(pickable).isSubset(of: model.picked)
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tier == .safe ? "Safe to remove" : "Your call").font(.title3.weight(.semibold)).foregroundStyle(tier == .safe ? Theme.clear : Theme.caution)
                    Text(tier == .safe ? "Passed every check. Click one to see the checks." : "Probably not needed, but at least one check raised a question.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if tier == .safe, !pickable.isEmpty {
                    Button(all ? "Choose None" : "Choose All") { if all { model.picked.subtract(pickable) } else { model.picked.formUnion(pickable) }; model.updatePicked() }
                }
                let open = items.filter { !$0.missingOriginals.isEmpty }
                if tier == .review, !open.isEmpty {
                    Button(model.comparing.isEmpty ? "Compare \(plural(open.count, "Folder")) With Originals" : "Comparing \(model.compared) of \(model.toCompare)…") { model.compareOriginals(open) }
                        .disabled(!model.comparing.isEmpty).help("Downloads the published packages from the npm registry and compares every file. Folders that match move to “Safe to remove”.")
                }
            }.padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 4)
            ForEach(Category.allCases, id: \.self) { c in
                let group = items.filter { $0.category == c }
                if !group.isEmpty {
                    HStack { Text(c.rawValue).font(.callout.weight(.semibold)); Spacer(); Text(plural(group.count, "item")).font(.caption).foregroundStyle(.secondary) }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4)
                    ForEach(group) { SuggestionRow(s: $0) }
                }
            }
        }
    }
}

struct SuggestionRow: View {
    @Environment(AppModel.self) private var model
    let s: Suggestion
    var body: some View {
        let on = model.picked.contains(s.id), focus = model.focused == s.id
        HStack(spacing: 10) {
            if s.action == .trash {
                Toggle("Choose \(s.title) in \(s.location)", isOn: Binding(get: { on }, set: { v in if v { model.picked.insert(s.id) } else { model.picked.remove(s.id) }; model.focused = s.id; model.updatePicked() })).toggleStyle(.checkbox).labelsHidden()
            } else { Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary).frame(width: 16).help("Has its own button on the right") }
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).lineLimit(1).truncationMode(.middle)
                Text(s.location).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(s.rule.hasPrefix("home.") ? "" : When.ago(s.lastUsed)).font(.caption).foregroundStyle(.secondary).frame(width: 96, alignment: .trailing)
            VStack(alignment: .trailing, spacing: 1) {
                Text(s.action == .gitCompact ? "Varies" : Fmt.bytes(s.reclaim)).monospacedDigit().fontWeight(.medium)
                if s.reclaim * 10 < s.alloc * 8 { Text("of \(Fmt.bytes(s.alloc))").font(.caption).foregroundStyle(.secondary).monospacedDigit() }
            }.frame(width: 84, alignment: .trailing).help(s.reclaim * 10 < s.alloc * 8 ? "It takes \(Fmt.bytes(s.alloc)), but most of that is shared with copies elsewhere or stays in place." : "Space you get back")
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(focus ? AnyShapeStyle(Theme.action.opacity(0.14)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 6).contentShape(Rectangle()).onTapGesture { model.focused = s.id }
        .contextMenu {
            Button("Show in Finder") { model.finder(s.paths) }
            Button("Show on Map") { model.reveal(s.paths[0]) }
            Button("Copy Path") { model.copy(s.paths.joined(separator: "\n")) }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("\(s.title), \(s.location), frees \(Fmt.bytes(s.reclaim))").accessibilityAction { model.focused = s.id }
    }
}

struct Detail: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let s = model.suggestions.first(where: { $0.id == model.focused }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(s.title).font(.title3.weight(.semibold)).textSelection(.enabled)
                        Text(s.what).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 5) {
                        GridRow { Text("Takes up").foregroundStyle(.secondary); Text(Fmt.bytes(s.alloc)).monospacedDigit() }
                        GridRow { Text("Frees").foregroundStyle(.secondary); Text(s.action == .gitCompact ? "Known afterwards" : (s.action == .gitTrim ? "About " : "") + Fmt.bytes(s.reclaim)).monospacedDigit().fontWeight(.medium) }
                        GridRow { Text(s.rule.hasPrefix("home.") ? "Newest file" : "Last worked on").foregroundStyle(.secondary); Text(When.short(s.lastUsed)) }
                        GridRow { Text("Where").foregroundStyle(.secondary); Text(s.location).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    }.font(.callout)
                    if s.action == .trash, s.reclaim * 10 < s.alloc * 8 {
                        Text("Most of its files share storage with identical copies elsewhere, such as a package cache. Remove those too and the full size comes back.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text(s.tier == .safe ? "Why this is safe" : "What was checked").font(.headline)
                        ForEach(s.checks.sorted { ($0.state == .caution ? 0 : 1) < ($1.state == .caution ? 0 : 1) }, id: \.self) { c in
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Image(systemName: c.state == .pass ? "checkmark" : "exclamationmark.triangle.fill").font(.caption.weight(.bold)).foregroundStyle(c.state == .pass ? Theme.clear : Theme.caution).frame(width: 14).accessibilityLabel(c.state == .pass ? "Passed" : "Caution")
                                Text(c.text).fixedSize(horizontal: false, vertical: true)
                            }.font(.callout)
                        }
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Getting it back").font(.headline)
                        Text(s.restore).font(.callout).fixedSize(horizontal: false, vertical: true)
                        if let c = s.command {
                            HStack(alignment: .top) {
                                Text(c).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 4)
                                Button { model.copy(c) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain).foregroundStyle(.secondary).help("Copy command").accessibilityLabel("Copy command")
                            }.padding(9).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                    if s.canWriteRequirements {
                        VStack(alignment: .leading, spacing: 7) {
                            Button { model.writeRequirements(s) } label: { HStack { if model.writingRequirements == s.id { ProgressView().controlSize(.small) }; Text(model.writingRequirements == s.id ? "Checking versions…" : "Create requirements.txt") }.frame(maxWidth: .infinity) }
                                .buttonStyle(.borderedProminent).controlSize(.large).disabled(model.writingRequirements != nil)
                            Text("Writes the exact installed versions into the project and asks the Python package index whether each can still be downloaded. An existing file is never overwritten.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !s.missingOriginals.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            Button { model.compareOriginals([s]) } label: { HStack { if model.comparing.contains(s.id) { ProgressView().controlSize(.small) }; Text(model.comparing.contains(s.id) ? "Comparing \(model.compared) of \(model.toCompare)…" : "Compare With Originals") }.frame(maxWidth: .infinity) }
                                .buttonStyle(.borderedProminent).controlSize(.large).disabled(!model.comparing.isEmpty)
                            Text("Downloads \(plural(s.missingOriginals.count, "published package")) from the npm registry and compares every file. Nothing in your folder is changed.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if s.action != .trash {
                        Button { model.runGit(s) } label: { HStack { if model.busyRepo == s.id { ProgressView().controlSize(.small) }; Text(model.busyRepo == s.id ? "Working…" : s.action == .gitCompact ? "Pack History" : "Trim Old Versions") }.frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busyRepo != nil)
                    }
                    HStack { Button("Show in Finder") { model.finder(s.paths) }; Button("Show on Map") { model.reveal(s.paths[0]) } }
                }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Click an item").font(.headline)
                Text("You will see what it is, which checks it passed, and how to get it back.").foregroundStyle(.secondary)
            }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
