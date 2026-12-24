import SwiftUI
import AppKit
import PulseCore

// Lighter in Dark Mode, where the deep teal is too faint to read as a button label.
private let careAccent = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(red: 0.10, green: 0.60, blue: 0.51, alpha: 1)
        : NSColor(red: 0.03, green: 0.43, blue: 0.37, alpha: 1)
})

struct CareView: View {
    @ObservedObject var model: CareModel
    @StateObject private var voice = LocalVoiceAssistant()
    @State private var confirmRecovery = false
    @State private var maintenance: MaintenanceAction?
    @State private var reviewCategory: String?
    @State private var visibleCount = 200
    @State private var expanded = Set<String>()
    @State private var shownInGroup: [String: Int] = [:]
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "leaf.circle.fill").font(.system(size: 31)).foregroundStyle(careAccent)
                    VStack(alignment: .leading) { Text("PulseCare").font(.title2.bold()); Text("Care, on your terms.").font(.caption).foregroundStyle(.secondary) }
                }.padding(22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your Mac")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                    ForEach(CareModule.allCases) { module in nav(module) }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 6) {
                    Label("Quiet by default", systemImage: "moon.zzz").font(.callout.weight(.medium))
                    Text("Scans run only when you ask. Closing the window quits the app unless you keep the menu bar icon.").font(.caption).foregroundStyle(.secondary)
                    if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String { Text("Version \(version)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                }.padding(20)
            }
            .frame(width: 230)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(.regularMaterial)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider()
                if model.module == .dashboard { HealthPanel(model: model) }
                else if model.module == .assistant { assistant }
                else { workspace }
                if !model.message.isEmpty {
                    ScrollView { Text(model.message).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(14) }
                        .frame(maxHeight: 120).background(careAccent.opacity(0.06)).accessibilityLabel("Operation message")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            .background(Color(nsColor: .windowBackgroundColor))
        }.tint(careAccent)
        .sheet(isPresented: $model.recovering) { recovery }
        .alert("Move selected items to Trash?", isPresented: $confirmRecovery) {
            Button("Move \(counted(model.chosen.count, "item"))") { model.recoverSelected(toTrash: true) }
            if model.lacksFullDiskAccess { Button("Open Settings") { model.openFullDiskAccess() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.moveConfirmation)
        }
        .alert(item: $maintenance) { action in
            Alert(title: Text(action.title), message: Text(action.explanation), primaryButton: .default(Text("Run")) { model.run(action) }, secondaryButton: .cancel())
        }
    }
    private func nav(_ module: CareModule) -> some View {
        let selected = model.module == module
        return Button { model.navigate(module); reviewCategory = nil; visibleCount = 200 } label: {
            HStack(spacing: 8) {
                Label(module.title, systemImage: module.symbol)
                    .font(.system(size: 13, weight: .regular))
                Spacer(minLength: 4)
                if model.favorites.contains(module.rawValue) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(careAccent)
                        .accessibilityLabel("Favorite")
                }
            }
            .foregroundStyle(selected ? careAccent : .primary)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34, alignment: .leading)
            .background(selected ? careAccent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.busy)
    }
    private var showingResults: Bool {
        ![.dashboard, .assistant].contains(model.module) && panel == nil && model.report != nil
    }
    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.module.title).font(.system(size: showingResults ? 20 : 30, weight: .semibold, design: .rounded))
                if !showingResults { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer()
            Button { model.toggleFavorite() } label: { Image(systemName: model.favorites.contains(model.module.rawValue) ? "star.fill" : "star") }.help("Toggle favorite")
            Button("Recovery", systemImage: "clock.arrow.circlepath") { model.loadRecovery() }
        }.padding(.horizontal, 26).padding(.vertical, showingResults ? 12 : 26)
    }
    private var subtitle: String {
        switch model.module {
        case .smart: return "Inspect first. Review the details. Choose what changes."
        case .dashboard: return "What your Mac is doing now."
        case .assistant: return "Find a maintenance task using plain words."
        case .email: return "Inspect the local Apple Mail index. No account sign-in or network connection is used."
        default: return "Review each result before you change anything."
        }
    }
    private var workspace: some View {
        VStack(alignment: .leading, spacing: showingResults ? 10 : 16) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(model.features) { f in
                        Button { model.choose(f); reviewCategory = nil; visibleCount = 200 } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(f.title).font(.callout.weight(.semibold))
                                if !showingResults { Text(status(f.status)).font(.caption).foregroundStyle(.secondary) }
                            }.padding(showingResults ? 8 : 12).frame(minWidth: 132, alignment: .leading)
                                .background(model.feature.id == f.id ? careAccent.opacity(0.10) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(model.feature.id == f.id ? careAccent : .clear))
                        }.buttonStyle(.plain).disabled(model.busy)
                    }
                }.padding(.horizontal, 26).padding(.vertical, 3)
            }
            VStack(alignment: .leading, spacing: 10) {
                if !showingResults {
                    Text(model.feature.title).font(.title3.weight(.semibold))
                    Text(model.feature.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if panel == nil, model.feature.scan != nil {
                HStack {
                    Image(systemName: "folder").foregroundStyle(careAccent)
                    Text(model.root.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).help(model.root.path)
                    if model.feature.scan == .space { Button { model.drill(model.root.deletingLastPathComponent()) } label: { Image(systemName: "arrow.up") }.help("Scan parent folder").disabled(model.busy || model.root.path == "/") }
                    Spacer(); Button(model.feature.scan == .documentVersions ? "Choose Document…" : model.feature.scan == .appResources ? "Choose App…" : "Choose Folder…") { model.chooseFolder() }.disabled(model.busy)
                    if model.busy { Button("Cancel Scan") { model.cancel() }.disabled(!model.isScanning) }
                    else { Button(model.feature.scan == .appLeftovers ? "Review Leftovers" : "Scan", systemImage: "magnifyingglass") { model.scan() }.buttonStyle(.borderedProminent) }
                }
                }
                if model.feature.id == "performance.snapshots" { Button("Inspect Local Snapshots") { model.inspectSnapshots() }.disabled(model.busy) }
                if model.module == .email || model.feature.id == "cleanup.mailtrash" { Button("Inspect Local Mail", systemImage: "envelope.badge") { model.inspectLocalMail() }.disabled(model.busy) }
                if model.module == .cloud { Button("Inspect Local Folders", systemImage: "externaldrive") { model.inspectLocalCloud() }.disabled(model.busy) }
                if model.work != nil { WorkStrip(model: model) }
                else if model.busy { ProgressView().progressViewStyle(.linear).accessibilityLabel("Working") }
            }.padding(.horizontal, 26)
            if model.lacksFullDiskAccess, [.smart, .cleanup, .protection].contains(model.module), model.feature.id != "protection.wifi" { AccessBanner(model: model) }
            if !model.securityChecks.isEmpty, model.module == .smart, panel == nil { SecurityStatus(model: model) }
            if let panel { panel }
            else if let report = model.report { results(report) }
            else if let snapshots = model.snapshotNames {
                List(snapshots, id: \.self) { Text($0).font(.caption.monospaced()).textSelection(.enabled) }
            }
            else if model.module == .performance { maintenanceTools }
            else if model.module == .tools { toolbox }
            else if (model.module == .email || model.feature.id == "cleanup.mailtrash"), let report = model.localMail { localMail(report) }
            else if model.module == .cloud, !model.localCloud.isEmpty { localCloud(model.localCloud) }
            // Left out when there is no room, so it never pushes the header out of a small window.
            else { ViewThatFits(in: .vertical) { if model.busy { waiting } else { emptyState }; Color.clear.frame(height: 0) } }
            Spacer(minLength: 0)
        }.padding(.top, showingResults ? 10 : 20)
    }
    /// Features with their own controls instead of a folder scan.
    private var panel: AnyView? {
        switch model.feature.id {
        case "protection.browser": return AnyView(PrivacyPanel(model: model, macOSOnly: false))
        case "protection.recent": return AnyView(PrivacyPanel(model: model, macOSOnly: true))
        case "protection.wifi": return AnyView(WiFiPanel(model: model))
        case "applications.updater", "smart.updates": return AnyView(UpdatesPanel(model: model))
        default: return nil
        }
    }
    private var waiting: some View {
        VStack(spacing: 14) {
            Image(systemName: model.module.symbol).font(.system(size: 52, weight: .light)).foregroundStyle(careAccent).accessibilityHidden(true)
            Text(model.isScanning ? "Looking through your files" : "Working").font(.title2.weight(.medium))
            if model.isScanning { Text("You can keep using your Mac. A scan only reads, so nothing is moved or deleted.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }
    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: model.module.symbol).font(.system(size: 52, weight: .light)).foregroundStyle(careAccent).accessibilityHidden(true)
            Text(model.feature.status == .systemManaged ? status(.systemManaged) : "Ready when you are").font(.title2.weight(.medium))
            Text(model.feature.scan == nil ? model.feature.detail : "Choose a folder and scan. Nothing is preselected or removed automatically.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
            if model.feature.status == .systemManaged { Button("Open System Controls") { model.openControls() } }
            if model.feature.status == .integrationRequired { Text("PulseCare can’t do this yet.").font(.caption).foregroundStyle(.secondary) }
            if !model.message.isEmpty { Text(model.message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }
    private func localMail(_ report: LocalMailReport) -> some View {
        let feature = model.feature.id
        let messages = report.messages(for: feature).filter {
            model.query.isEmpty || ($0.sender + " " + $0.subject + " " + $0.mailbox).localizedCaseInsensitiveContains(model.query)
        }
        let grouped = feature == "email.senders"
        let sections = Dictionary(grouping: messages) { message in
            grouped ? (message.sender.isEmpty ? "Unknown sender" : message.sender.lowercased()) : ""
        }
        return VStack(alignment: .leading, spacing: 10) {
            TextField("Search local sender, subject or mailbox", text: $model.query).textFieldStyle(.roundedBorder)
            Text("\(messages.count) local messages • \(report.databaseCount) Mail indexes").font(.headline)
            if report.partial { Label("Partial local index results", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            ForEach(report.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            Text("Read-only index view. Newsletter matching is a heuristic. PulseCare does not delete, archive, send, unsubscribe or alter mailbox state.").font(.caption).foregroundStyle(.secondary)
            List {
                ForEach(sections.keys.sorted(), id: \.self) { sender in
                    Section {
                        ForEach(sections[sender] ?? []) { message in
                VStack(alignment: .leading, spacing: 4) {
                    HStack { Text(message.sender.isEmpty ? "Unknown sender" : message.sender).font(.callout.weight(.semibold)); Spacer(); if message.newsletterHint { Text("Possible newsletter").font(.caption).foregroundStyle(.orange) }; if message.attachmentCount > 0 { Label("\(message.attachmentCount)", systemImage: "paperclip").font(.caption) } }
                    Text(message.subject.isEmpty ? "(No subject)" : message.subject).font(.callout)
                    Text("\(message.mailbox) • \(message.date?.formatted(date: .abbreviated, time: .shortened) ?? "Date unavailable")").font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 5)
                        }
                    } header: {
                        if grouped { Text("\(sender) (\(sections[sender]?.count ?? 0))") }
                    }
                }
            }.listStyle(.inset)
        }.padding(.horizontal, 26)
    }
    private func localCloud(_ providers: [LocalCloudProvider]) -> some View {
        let filter: String? = switch model.feature.id {
        case "cloud.icloud": "icloud"
        case "cloud.dropbox": "dropbox"
        case "cloud.gdrive": "google"
        case "cloud.onedrive": "onedrive"
        default: nil
        }
        let visible = filter.map { key in providers.filter { $0.name.localizedCaseInsensitiveContains(key) } } ?? providers
        return VStack(alignment: .leading, spacing: 12) {
            Text("Local provider folders").font(.headline)
            Text("Counts only local visible files. Online-only placeholders, remote files and sync completion are not verified. No network calls are made.").font(.caption).foregroundStyle(.secondary)
            List(visible) { provider in
                VStack(alignment: .leading, spacing: 5) {
                    HStack { Text(provider.name).font(.callout.weight(.semibold)); Spacer(); Text(provider.exists ? "Available" : "Not found").font(.caption).foregroundStyle(.secondary) }
                    Text(provider.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                    Text("\(provider.visibleItems) visible files • \(displayBytes(provider.localBytes))").font(.caption)
                    Text(provider.note).font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 5)
            }.listStyle(.inset)
        }.padding(.horizontal, 26)
    }
    private func results(_ report: ScanReport) -> some View {
        let isSmart = model.feature.id == "smart.quick"
        let grouped = report.kind == .cleanup
        let counts: [String: Int] = !isSmart ? [:] : grouped
            ? model.groups.reduce(into: [:]) { $0[$1.category, default: 0] += $1.findings.count }
            : report.findings.reduce(into: [:]) { $0[$1.category, default: 0] += 1 }
        let category = isSmart ? reviewCategory.flatMap { counts[$0] == nil ? nil : $0 } : nil
        let groups = grouped ? model.shownGroups(in: category) : []
        let findings = grouped ? [] : model.shownFindings(in: category)
        let anyMovable = model.directAction != nil || report.findings.contains(where: \.recoverable)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(grouped ? "\(counted(report.findings.count, "file")) in \(counted(model.groups.count, "folder"))" : counted(report.findings.count, "item")).font(.title3.bold()).lineLimit(1).layoutPriority(1)
                Text("\(report.examined.formatted()) examined in \(report.elapsed, specifier: "%.0f")s").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if report.partial { Label("Partial results", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange) }
                Spacer()
                if isSmart {
                    Picker("Review category", selection: $reviewCategory) {
                        Text("All findings (\(report.findings.count))").tag(nil as String?)
                        ForEach(counts.keys.sorted(), id: \.self) { category in
                            Text("\(category) (\(counts[category] ?? 0))").tag(Optional(category))
                        }
                    }
                    .labelsHidden().frame(maxWidth: 190)
                    .onChange(of: reviewCategory) { _ in visibleCount = 200 }
                }
                TextField(grouped ? "Search folders" : "Search results", text: $model.search).textFieldStyle(.roundedBorder).frame(width: 150)
                    .onChange(of: model.search) { _ in visibleCount = 200 }
                Button { model.exportReport() } label: { Image(systemName: "square.and.arrow.up") }.help("Export these results as JSON").accessibilityLabel("Export JSON")
            }.padding(.horizontal, 26)
            if !report.warnings.isEmpty {
                DisclosureGroup(counted(report.warnings.count, "note") + " about this scan") {
                    ScrollView { Text(report.warnings.joined(separator: "\n")).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 90)
                }.padding(.horizontal, 26)
            }
            if report.kind == .space { spaceBars(report) }
            List {
                if grouped {
                    ForEach(Array(groups.prefix(visibleCount))) { group in
                        if group.findings.count == 1 { findingRow(group.findings[0], report, anyMovable) }
                        else {
                            groupRow(group)
                            if expanded.contains(group.id) {
                                let shown = shownInGroup[group.id] ?? 100
                                ForEach(Array(group.findings.prefix(shown))) { findingRow($0, report, anyMovable).padding(.leading, 44) }
                                if shown < group.findings.count { Button("Show 100 more (showing \(shown) of \(group.findings.count))") { shownInGroup[group.id] = shown + 100 }.padding(.leading, 44) }
                            }
                        }
                    }
                } else {
                    ForEach(Array(findings.prefix(visibleCount))) { findingRow($0, report, anyMovable) }
                }
                let total = grouped ? groups.count : findings.count
                if total == 0, !model.search.isEmpty { Text("Nothing here matches “\(model.search)”.").font(.callout).foregroundStyle(.secondary) }
                if visibleCount < total { Button("Show 200 more (showing \(visibleCount) of \(total))") { visibleCount += 200 } }
            }.listStyle(.inset)
            if let action = model.directAction {
                DirectActionBar(model: model, action: action)
            } else if anyMovable {
                HStack {
                    let unmeasured = model.chosen.contains { $0.snapshot.directory && $0.measuredBytes == nil }
                    Text("\(model.chosen.count) selected • \(displayBytes(model.selectedBytes))\(unmeasured ? " + folders of unknown size" : "")").font(.callout)
                    Spacer()
                    if model.canSelectAll {
                        let available = grouped ? groups.reduce(0) { $0 + $1.selectableIDs.count } : findings.filter(\.recoverable).count
                        Button("Select All \(available.formatted())") { model.selectAll(in: category) }
                            .disabled(available == 0 || model.busy)
                            .help("Selects every item that can be moved in this view, including items not shown yet.")
                    }
                    Button("Clear Selection") { model.selection = [] }.disabled(model.selection.isEmpty || model.busy)
                    Button("Move to Trash…") { confirmRecovery = true }.buttonStyle(.borderedProminent).disabled(model.chosen.isEmpty || model.busy)
                }.padding(.horizontal, 26).padding(.bottom, 18)
            } else {
                Label("Read-only review. Use Finder or the owning app to make changes.", systemImage: "eye").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 26).padding(.bottom, 18)
            }
        }
    }
    private func groupRow(_ group: FindingGroup) -> some View {
        let state = model.ticked(group), open = expanded.contains(group.id), movable = group.selectableIDs.count
        return HStack(alignment: .top, spacing: 12) {
            Button { model.toggle(group) } label: {
                Image(systemName: state == .all ? "checkmark.square.fill" : state == .some ? "minus.square.fill" : "square")
                    .font(.title3).foregroundStyle(state == .none ? Color.secondary : careAccent)
            }.buttonStyle(.plain).disabled(movable == 0 || model.busy).opacity(movable == 0 ? 0 : 1).accessibilityHidden(movable == 0)
                .accessibilityLabel("Select \(group.name)").accessibilityValue(state == .all ? "Selected" : state == .some ? "Partly selected" : "Not selected")
            Button { if open { expanded.remove(group.id) } else { expanded.insert(group.id) } } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").frame(width: 14).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(group.name).font(.callout.weight(.semibold))
                        Text("\(group.category) • \(counted(group.findings.count, "file"))\(movable == group.findings.count ? "" : " • \(movable.formatted()) can be moved")").font(.caption).foregroundStyle(.secondary)
                        Text(group.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(group.folder)
                        if movable == 0, let reason = group.findings.first?.reason { Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(reason) }
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint(open ? "Hides the files" : "Shows the files")
            Text(displayBytes(group.bytes)).font(.callout.monospacedDigit())
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: group.folder)]) } label: { Image(systemName: "arrow.up.forward.square") }.help("Reveal in Finder")
        }.padding(.vertical, 6)
        .contextMenu { Button("Never Touch Anything in \(group.name)") { model.neverTouch(group.folder) }.disabled(model.busy) }
    }
    @ViewBuilder private func findingRow(_ finding: Finding, _ report: ScanReport, _ anyMovable: Bool) -> some View {
                    let title = finding.title(in: report.kind), selectable = model.isSelectable(finding)
                    let sizeLabel = finding.snapshot.directory && finding.measuredBytes == nil
                        ? ([ScanKind.applications, .applicationUsage, .appResources, .appIntegrity].contains(report.kind) ? "Bundle" : "Folder")
                        : displayBytes(finding.bytes)
                    HStack(alignment: .top, spacing: 12) {
                        // Rows that can never be ticked show no box; the gap keeps the names lined up.
                        if anyMovable { Toggle("Select \(title)", isOn: Binding(get: { model.selection.contains(finding.id) }, set: { if $0 { model.selection.insert(finding.id) } else { model.selection.remove(finding.id) } })).labelsHidden().disabled(!selectable || model.busy).opacity(selectable ? 1 : 0).accessibilityHidden(!selectable) }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).font(.callout.weight(.medium))
                            Text(finding.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(finding.path)
                            Text(finding.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(finding.reason)
                        }
                        Spacer()
                        Text(sizeLabel).font(.callout.monospacedDigit())
                        if report.kind == .space && finding.snapshot.directory { Button("Open") { model.drill(URL(fileURLWithPath: finding.path)) }.disabled(model.busy) }
                        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: finding.path)]) } label: { Image(systemName: "arrow.up.forward.square") }.help("Reveal in Finder")
                    }.padding(.vertical, 6)
                    .contextMenu { Button("Never Touch This") { model.neverTouch(finding.path) }.disabled(model.busy) }
    }
    private func spaceBars(_ report: ScanReport) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Scanned files: \(displayBytes(report.totalLogicalBytes)) logical • \(displayBytes(report.totalAllocatedBytes)) allocated").font(.caption)
            DiskMap(findings: Array(report.findings.prefix(24))) { f in if f.snapshot.directory { model.drill(URL(fileURLWithPath: f.path)) } else { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.path)]) } }.frame(height: 190)
            Text("Tile area represents logical file size. Open a folder to drill down; files open in Finder. At most 24 tiles are shown; the list includes the remaining results.").font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal, 26)
    }
    private var maintenanceTools: some View {
        ScrollView { VStack(alignment: .leading, spacing: 16) {
            ForEach(Self.maintenanceActions) { action in
                HStack { VStack(alignment: .leading, spacing: 5) { Text(action.title).font(.headline); Text(action.explanation).font(.caption).foregroundStyle(.secondary) }; Spacer(); Button("Review…") { maintenance = action }.disabled(model.busy) }
                Divider()
            }
            Button("Open Login & Background Items") { model.openControls() }
            Button("Inspect Memory Usage") { model.navigate(.dashboard); model.refreshHealth() }
        }.padding(26) }
    }
    /// Leaves out tools that are not installed on this Mac.
    private static let maintenanceActions = MaintenanceAction.allCases.filter { !$0.commands().isEmpty }
    private var assistant: some View {
        VStack(alignment: .leading, spacing: 16) {
            TextField("Find a task: duplicates, DNS, downloads…", text: $model.query).textFieldStyle(.roundedBorder)
            HStack(spacing: 12) {
                Button(voice.isRecording ? "Stop Voice Search" : "Speak Search Query", systemImage: voice.isRecording ? "stop.fill" : "mic") {
                    if voice.isRecording { voice.stop() } else { voice.start() }
                }
                .disabled(model.busy || voice.isStarting)
                Text(voice.status).font(.caption).foregroundStyle(.secondary)
            }
            Text("Local task search. No model, cloud service or conversation history is used.").font(.caption).foregroundStyle(.secondary)
            List(FeatureCatalog.all.filter { !model.query.isEmpty && ($0.title + " " + $0.detail).localizedCaseInsensitiveContains(model.query) }) { f in
                Button { model.navigate(f.module); model.choose(f) } label: { VStack(alignment: .leading, spacing: 5) { Text(f.title).font(.headline); Text("\(f.module.title) • \(status(f.status))").font(.caption).foregroundStyle(.secondary) } }.buttonStyle(.plain).padding(.vertical, 5)
            }
        }.padding(26)
            .onChange(of: voice.transcript) { transcript in if !transcript.isEmpty { model.query = transcript } }
            .onDisappear { voice.stop(cancel: true) }
    }
    private var toolbox: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Browser Care extension").font(.headline)
            Text("The bundled Chrome extension reviews tabs, finds duplicate URLs, discards inactive tabs and closes selected tabs. Per-tab CPU and memory metrics need additional integration.").font(.callout).foregroundStyle(.secondary)
            Button("Reveal Browser Care") {
                let url = Bundle.main.resourceURL?.appendingPathComponent("BrowserCare") ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BrowserCare")
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            Divider()
            Text("Screen cleaning display").font(.headline)
            Text("Shows a black display. Escape exits. Input is still active.").font(.caption).foregroundStyle(.secondary)
            Button("Open Black Display") { ScreenCleaning.open() }
        }.padding(26)
    }
    private var recovery: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text("Recovery").font(.title.bold()); Spacer(); Button("Done") { model.recovering = false } }
            Text("Files remain on disk. Restore keeps existing files safe; Move to Trash delegates final removal to Finder. Put Back returns a trashed item to its original folder and never replaces a file that is there now.").font(.callout).foregroundStyle(.secondary)
            if model.lacksFullDiskAccess { AccessBanner(model: model, text: "Put Back needs Full Disk Access, which is off. Turn it on for PulseCare, then reopen it.").padding(.horizontal, -26) }
            List {
                Section("Held in Recovery") {
                    if model.recoveryEntries.isEmpty { Text("No items").font(.callout).foregroundStyle(.secondary) }
                    ForEach(model.recoveryEntries) { entry in
                        HStack {
                            VStack(alignment: .leading) { Text(URL(fileURLWithPath: entry.original.path).lastPathComponent).font(.headline); Text(entry.original.path).font(.caption).lineLimit(2).textSelection(.enabled) }
                            Spacer(); Button("Restore") { model.restore(entry) }; Button("Move to Trash") { model.trash(entry) }
                        }.padding(.vertical, 6)
                    }
                }
                Section {
                    if model.trashRecords.isEmpty { Text("No items").font(.callout).foregroundStyle(.secondary) }
                    ForEach(model.trashRecords) { record in
                        DisclosureGroup("\(record.created.formatted(date: .abbreviated, time: .shortened)) • \(counted(record.items.count, "item"))") {
                            let restorable = record.items.filter(\.canPutBack).count
                            if restorable > 1 { Button("Put Back All \(restorable)") { model.putBackAll(record) }.disabled(model.busy) }
                            ForEach(record.items.prefix(200), id: \.original) { item in trashedItem(item, in: record) }
                            if record.items.count > 200 { Text("And \(record.items.count - 200) more. Put Back All includes them.").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                } header: {
                    HStack {
                        Text("Moved to Trash"); Spacer()
                        Button("Clear List") { model.clearTrashRecords() }.disabled(model.trashRecords.isEmpty)
                            .help("Forgets where these items came from. Files in Trash stay there.")
                    }
                }
                Section("Removed for good") {
                    if model.removals.isEmpty { Text("No entries").font(.callout).foregroundStyle(.secondary) }
                    ForEach(Array(model.removals.enumerated()), id: \.offset) { _, removal in
                        DisclosureGroup("\(removal.date.formatted(date: .abbreviated, time: .shortened)) • \(removal.action) • \(removal.items.count)") {
                            ForEach(removal.items, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                        }
                    }
                }
                Section("Never touched") {
                    if model.excluded.isEmpty { Text("Right-click a scan result to add one.").font(.callout).foregroundStyle(.secondary) }
                    ForEach(model.excluded, id: \.self) { path in
                        HStack { Text(path).font(.caption).lineLimit(2).textSelection(.enabled); Spacer(); Button("Allow Again") { model.allowAgain(path) } }
                    }
                }
            }
            WorkStrip(model: model)
            if !model.message.isEmpty { Text(model.message).font(.caption).foregroundStyle(.secondary) }
        }.padding(24).frame(width: 780, height: 480)
    }
    private func trashedItem(_ item: TrashRecord.Item, in record: TrashRecord) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(URL(fileURLWithPath: item.original).lastPathComponent).font(.headline)
                Text(item.original).font(.caption).lineLimit(2).textSelection(.enabled)
                if item.trashed == nil { Text("Its place in Trash was not recorded. It may still be in its original folder.").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if item.canPutBack { Button("Put Back") { model.putBack(item, from: record) } }
            if let trashed = item.trashed { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: trashed)]) } }
        }.padding(.vertical, 6)
    }
    private func status(_ s: FeatureStatus) -> String { switch s { case .implemented: return "Available"; case .partial: return "Limited"; case .reviewOnly: return "Review only"; case .systemManaged: return "Managed by macOS"; case .integrationRequired: return "Integration required" } }
}

@MainActor enum ScreenCleaning {
    static var window: NSWindow?
    static func open() {
        if let window { window.makeKeyAndOrderFront(nil); return }
        let w = ScreenCleaningWindow(contentRect: NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
        w.backgroundColor = .black; w.level = .floating; w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: ZStack { Color.black; VStack { Spacer(); Button("Exit Screen Cleaning (Esc)") { [weak w] in w?.close() }.keyboardShortcut(.escape, modifiers: []).padding(40).foregroundStyle(.gray) } })
        w.makeKeyAndOrderFront(nil); window = w
    }
}

@MainActor final class ScreenCleaningWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close() } else { super.keyDown(with: event) }
    }
    override func close() {
        super.close()
        contentView = nil
        if ScreenCleaning.window === self { ScreenCleaning.window = nil }
    }
}
