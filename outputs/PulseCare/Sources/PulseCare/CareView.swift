import SwiftUI
import AppKit
import PulseCore

private let careAccent = Color(red: 0.03, green: 0.43, blue: 0.37)

struct CareView: View {
    @ObservedObject var model: CareModel
    @StateObject private var voice = LocalVoiceAssistant()
    @State private var confirmRecovery = false
    @State private var maintenance: MaintenanceAction?
    @State private var reviewCategory: String?
    @State private var visibleCount = 200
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
                    Text("Scans run only when requested. Closing the last window quits the app.").font(.caption).foregroundStyle(.secondary)
                }.padding(20)
            }
            .frame(width: 230)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(.regularMaterial)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider()
                if model.module == .dashboard { health }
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
        .alert("Move selected items to Recovery?", isPresented: $confirmRecovery) {
            Button("Move \(model.chosen.count) items") { model.recoverSelected() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(recoveryConfirmation)
        }
        .alert(item: $maintenance) { action in
            Alert(title: Text(action.title), message: Text(action.explanation), primaryButton: .default(Text("Run")) { model.run(action) }, secondaryButton: .cancel())
        }
    }
    private var recoveryConfirmation: String {
        if model.feature.id == "applications.uninstall" {
            let bundleCount = model.chosen.filter { $0.snapshot.directory }.count
            let fileCount = model.chosen.count - bundleCount
            return "Selected: \(bundleCount) app bundle and \(fileCount) associated files. PulseCare moves files first and leaves the app in place if a file move fails. You can restore moved items from Recovery."
        }
        return "Recovery keeps selected items on disk and lets you restore them. No space is reclaimed until you empty Trash."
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
    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.module.title).font(.system(size: 30, weight: .semibold, design: .rounded))
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.toggleFavorite() } label: { Image(systemName: model.favorites.contains(model.module.rawValue) ? "star.fill" : "star") }.help("Toggle favorite")
            Button("Recovery", systemImage: "clock.arrow.circlepath") { model.loadRecovery() }
        }.padding(26)
    }
    private var subtitle: String {
        switch model.module {
        case .smart: return "Inspect first. Review the details. Choose what changes."
        case .dashboard: return "A snapshot of your Mac, without constant polling."
        case .assistant: return "Find a maintenance task using plain words."
        case .email: return "Inspect the local Apple Mail index. No account sign-in or network connection is used."
        default: return "Focused tools with explicit scope and recoverable changes."
        }
    }
    private var workspace: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(model.features) { f in
                        Button { model.choose(f); reviewCategory = nil; visibleCount = 200 } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(f.title).font(.callout.weight(.semibold))
                                Text(status(f.status)).font(.caption).foregroundStyle(.secondary)
                            }.padding(12).frame(minWidth: 132, alignment: .leading)
                                .background(model.feature.id == f.id ? careAccent.opacity(0.10) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(model.feature.id == f.id ? careAccent : .clear))
                        }.buttonStyle(.plain).disabled(model.busy)
                    }
                }.padding(.horizontal, 26).padding(.vertical, 3)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(model.feature.title).font(.title3.weight(.semibold))
                Text(model.feature.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Image(systemName: "folder").foregroundStyle(careAccent)
                    Text(model.root.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).help(model.root.path)
                    if model.feature.scan == .space { Button { model.drill(model.root.deletingLastPathComponent()) } label: { Image(systemName: "arrow.up") }.help("Scan parent folder").disabled(model.busy || model.root.path == "/") }
                    Spacer(); Button(model.feature.scan == .documentVersions ? "Choose Document…" : model.feature.scan == .appResources ? "Choose App…" : "Choose Folder…") { model.chooseFolder() }.disabled(model.busy)
                    if model.busy { Button("Cancel Scan") { model.cancel() }.disabled(!model.isScanning) }
                    else if model.feature.scan != nil { Button(model.feature.scan == .appLeftovers ? "Review Leftovers" : "Scan", systemImage: "magnifyingglass") { model.scan() }.buttonStyle(.borderedProminent) }
                }
                if model.feature.id == "performance.snapshots" { Button("Inspect Local Snapshots") { model.inspectSnapshots() }.disabled(model.busy) }
                if model.module == .email || model.feature.id == "cleanup.mailtrash" { Button("Inspect Local Mail", systemImage: "envelope.badge") { model.inspectLocalMail() }.disabled(model.busy) }
                if model.module == .cloud { Button("Inspect Local Folders", systemImage: "externaldrive") { model.inspectLocalCloud() }.disabled(model.busy) }
                if model.busy { ProgressView().progressViewStyle(.linear).accessibilityLabel("Working") }
            }.padding(.horizontal, 26)
            if let report = model.report { results(report) }
            else if let snapshots = model.snapshotNames {
                List(snapshots, id: \.self) { Text($0).font(.caption.monospaced()).textSelection(.enabled) }
            }
            else if model.module == .performance { maintenanceTools }
            else if model.module == .tools { toolbox }
            else if (model.module == .email || model.feature.id == "cleanup.mailtrash"), let report = model.localMail { localMail(report) }
            else if model.module == .cloud, !model.localCloud.isEmpty { localCloud(model.localCloud) }
            else { emptyState }
            Spacer(minLength: 0)
        }.padding(.top, 20)
    }
    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: model.module.symbol).font(.system(size: 52, weight: .light)).foregroundStyle(careAccent).accessibilityHidden(true)
            Text(model.feature.scan == nil ? status(model.feature.status) : "Ready when you are").font(.title2.weight(.medium))
            Text(model.feature.scan == nil ? model.feature.detail : "Choose a folder and scan. Nothing is preselected or removed automatically.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
            if model.feature.status == .systemManaged { Button("Open System Controls") { model.openControls() } }
            if model.feature.status == .integrationRequired { Text("This capability is not implemented. See docs/features.json for the coverage ledger.").font(.caption).foregroundStyle(.secondary) }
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
        let groups = Dictionary(grouping: report.findings, by: \.category)
        let findings = isSmart ? (reviewCategory.flatMap { groups[$0] } ?? report.findings) : report.findings
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(report.findings.count) items").font(.title3.bold())
                Text("\(report.examined) examined • \(report.elapsed, specifier: "%.2f")s").font(.caption).foregroundStyle(.secondary)
                if report.partial { Label("Partial results", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange) }
                Spacer(); Button("Export JSON") { model.exportReport() }
            }.padding(.horizontal, 26)
            if !report.warnings.isEmpty {
                DisclosureGroup("\(report.warnings.count) coverage notes") { Text(report.warnings.joined(separator: "\n")).font(.caption).textSelection(.enabled) }.padding(.horizontal, 26)
            }
            if isSmart {
                Picker("Review category", selection: $reviewCategory) {
                    Text("All findings (\(report.findings.count))").tag(nil as String?)
                    ForEach(groups.keys.sorted(), id: \.self) { category in
                        Text("\(category) (\(groups[category]?.count ?? 0))").tag(Optional(category))
                    }
                }
                .padding(.horizontal, 26)
                .onChange(of: reviewCategory) { _ in visibleCount = 200 }
            }
            if report.kind == .space { spaceBars(report) }
            List {
                ForEach(Array(findings.prefix(visibleCount))) { finding in
                    let sizeLabel = finding.snapshot.directory && finding.measuredBytes == nil
                        ? ([ScanKind.applications, .appResources, .appIntegrity].contains(report.kind) ? "Bundle" : "Folder")
                        : displayBytes(finding.bytes)
                    HStack(alignment: .top, spacing: 12) {
                        Toggle("Select \(URL(fileURLWithPath: finding.path).lastPathComponent)", isOn: Binding(get: { model.selection.contains(finding.id) }, set: { if $0 { model.selection.insert(finding.id) } else { model.selection.remove(finding.id) } })).labelsHidden().disabled(!finding.recoverable || model.busy)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(URL(fileURLWithPath: finding.path).lastPathComponent).font(.callout.weight(.medium))
                            Text(finding.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(finding.path)
                            Text(finding.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(finding.reason)
                        }
                        Spacer()
                        Text(sizeLabel).font(.callout.monospacedDigit())
                        if report.kind == .space && finding.snapshot.directory { Button("Open") { model.drill(URL(fileURLWithPath: finding.path)) }.disabled(model.busy) }
                        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: finding.path)]) } label: { Image(systemName: "arrow.up.forward.square") }.help("Reveal in Finder")
                    }.padding(.vertical, 6)
                }
                if visibleCount < findings.count { Button("Show more items") { visibleCount += 200 } }
            }.listStyle(.inset)
            if report.findings.contains(where: \.recoverable) {
                HStack {
                    Text("\(model.chosen.count) selected • \(displayBytes(model.selectedBytes))").font(.callout)
                    Spacer(); Button("Clear Selection") { model.selection = [] }
                    Button("Move to Recovery…") { confirmRecovery = true }.buttonStyle(.borderedProminent).disabled(model.chosen.isEmpty || model.busy)
                }.padding(.horizontal, 26).padding(.bottom, 18)
            } else {
                Label("Read-only review. Use Finder or the owning app to make changes.", systemImage: "eye").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 26).padding(.bottom, 18)
            }
        }
    }
    private func spaceBars(_ report: ScanReport) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Scanned files: \(displayBytes(report.totalLogicalBytes)) logical • \(displayBytes(report.totalAllocatedBytes)) allocated").font(.caption)
            DiskMap(findings: Array(report.findings.prefix(24))) { f in if f.snapshot.directory { model.drill(URL(fileURLWithPath: f.path)) } else { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.path)]) } }.frame(height: 190)
            Text("Tile area represents logical file size. Open a folder to drill down; files open in Finder. At most 24 tiles are shown; the list includes the remaining results.").font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal, 26)
    }
    private var maintenanceTools: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(MaintenanceAction.allCases) { action in
                HStack { VStack(alignment: .leading, spacing: 5) { Text(action.title).font(.headline); Text(action.explanation).font(.caption).foregroundStyle(.secondary) }; Spacer(); Button("Review…") { maintenance = action }.disabled(model.busy) }
                Divider()
            }
            Button("Open Login & Background Items") { model.openControls() }
            Button("Inspect Memory Usage") { model.navigate(.dashboard); model.refreshHealth() }
        }.padding(26)
    }
    private var health: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack { Text("On-demand system snapshot").font(.headline); Spacer(); Button("Refresh", systemImage: "arrow.clockwise") { model.refreshHealth() }.disabled(model.busy) }
                if let h = model.health {
                    HStack(spacing: 14) {
                        metric("CPU", String(format: "%.1f%%", h.cpuPercent), "150 ms sample")
                        metric("Memory estimate", displayBytes(h.usedMemory), "of \(displayBytes(h.physicalMemory))")
                        metric("Available storage", displayBytes(h.diskAvailable), "of \(displayBytes(h.diskTotal))")
                    }
                    Label(h.battery, systemImage: "battery.100percent").font(.callout)
                    Text("Resource-heavy processes").font(.headline)
                    Text("PID     CPU%     RSS (KiB)     executable\n" + h.processes).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Text(h.notes.joined(separator: "\n")).font(.caption).foregroundStyle(.secondary)
                    Text("Captured \(h.captured.formatted()). Refresh is manual; there is no background sampler.").font(.caption).foregroundStyle(.secondary)
                } else { Text("Refresh to read current CPU, memory, battery and storage statistics.").foregroundStyle(.secondary) }
            }.padding(26)
        }
    }
    private func metric(_ title: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 10) { Text(title).font(.callout).foregroundStyle(.secondary); Text(value).font(.title.bold().monospacedDigit()); Text(detail).font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, alignment: .leading).padding(20).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }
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
            Text("Files remain on disk. Restore keeps existing files safe; Move to Trash delegates final removal to Finder.").font(.callout).foregroundStyle(.secondary)
            List(model.recoveryEntries) { entry in
                HStack {
                    VStack(alignment: .leading) { Text(URL(fileURLWithPath: entry.original.path).lastPathComponent).font(.headline); Text(entry.original.path).font(.caption).lineLimit(2).textSelection(.enabled) }
                    Spacer(); Button("Restore") { model.restore(entry) }; Button("Move to Trash") { model.trash(entry) }
                }.padding(.vertical, 6)
            }
            if !model.message.isEmpty { Text(model.message).font(.caption).foregroundStyle(.secondary) }
        }.padding(24).frame(width: 780, height: 480)
    }
    private func status(_ s: FeatureStatus) -> String { switch s { case .implemented: return "Available"; case .partial: return "Partial capability"; case .reviewOnly: return "Review only"; case .systemManaged: return "Managed by macOS"; case .integrationRequired: return "Integration required" } }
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
