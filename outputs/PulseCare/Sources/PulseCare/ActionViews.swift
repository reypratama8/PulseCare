import SwiftUI
import PulseCore

struct Confirmation: Identifiable {
    let id = UUID()
    let title: String, message: String, button: String
    var destructive = true
    let action: () -> Void
}
extension View {
    func confirm(_ item: Binding<Confirmation?>) -> some View {
        alert(item.wrappedValue?.title ?? "", isPresented: Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } }), presenting: item.wrappedValue) { value in
            Button(value.button, role: value.destructive ? .destructive : nil, action: value.action)
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
    }
}

struct AccessBanner: View {
    @ObservedObject var model: CareModel
    var text = "macOS is hiding some folders, such as Trash and Safari data. Turn on Full Disk Access for PulseCare, then reopen it."
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield").foregroundStyle(.orange).accessibilityHidden(true)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Open Settings") { model.openFullDiskAccess() }
        }.padding(12).background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10)).padding(.horizontal, 26)
    }
}

struct SecurityStatus: View {
    @ObservedObject var model: CareModel
    @State private var pending: Confirmation?
    @State private var expanded = false
    var body: some View {
        // One line until opened, so the results below keep their room.
        DisclosureGroup(isExpanded: $expanded) { grid } label: {
            Label(summary, systemImage: attention.isEmpty ? "checkmark.shield" : "exclamationmark.shield")
                .font(.callout).foregroundStyle(attention.isEmpty ? Color.secondary : .orange)
        }.padding(.horizontal, 26).confirm($pending)
    }
    private var attention: [String] { model.securityChecks.filter { $0.state == .attention }.map(\.title) }
    private var summary: String {
        if !attention.isEmpty { return "Needs attention: " + attention.joined(separator: ", ") }
        let good = model.securityChecks.filter { $0.state == .good }.count
        return "\(good) of \(model.securityChecks.count) macOS protections are on"
    }
    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 10)], alignment: .leading, spacing: 10) {
            ForEach(model.securityChecks) { check in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: check.state == .good ? "checkmark.shield" : check.state == .attention ? "exclamationmark.shield" : "questionmark.circle")
                        .foregroundStyle(check.state == .good ? .green : check.state == .attention ? .orange : .secondary)
                        .accessibilityLabel(check.state == .good ? "OK" : check.state == .attention ? "Needs attention" : "Unknown")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(check.title).font(.callout.weight(.medium))
                        Text(check.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if check.id == "firewall", check.state == .attention {
                            Button("Turn On…") { pending = Confirmation(title: "Turn on the firewall?", message: "macOS will ask for an administrator password. Some apps may then ask before they accept incoming connections.", button: "Turn On", destructive: false) { model.turnOnFirewall() } }.controlSize(.small).disabled(model.busy)
                        }
                    }
                    Spacer(minLength: 0)
                }.padding(10).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

struct PrivacyPanel: View {
    @ObservedObject var model: CareModel
    /// Recent activity shows only the macOS lists.
    let macOSOnly: Bool
    @State private var pending: Confirmation?
    var body: some View {
        let items = (model.privacyItems ?? []).filter { !macOSOnly || $0.owner == "macOS" }
        let open = Set(items.compactMap(\.bundleID)).filter(CareModel.isRunning)
        let owners = items.reduce(into: [String]()) { if $0.last != $1.owner { $0.append($1.owner) } }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(model.privacyItems == nil ? "Find Traces" : "Refresh", systemImage: "magnifyingglass") { model.findPrivacyItems() }.buttonStyle(.borderedProminent).disabled(model.busy)
                if !open.isEmpty { Label("Quit open browsers, then refresh. Their data can’t be deleted while they are open.", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange) }
            }
            if model.privacyItems != nil, items.isEmpty { Text("Nothing was found. If you use these browsers, check Full Disk Access.").font(.callout).foregroundStyle(.secondary) }
            List {
                ForEach(owners, id: \.self) { owner in
                    Section(owner) {
                        ForEach(items.filter { $0.owner == owner }) { item in
                            let blocked = item.bundleID.map(open.contains) ?? false
                            Toggle(isOn: Binding(get: { model.selection.contains(item.id) }, set: { if $0 { model.selection.insert(item.id) } else { model.selection.remove(item.id) } })) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) { Text(item.title).font(.callout.weight(.medium)); Text(blocked ? "Quit this browser first." : item.detail).font(.caption).foregroundStyle(.secondary) }
                                    Spacer(); Text(displayBytes(item.bytes)).font(.callout.monospacedDigit())
                                }
                            }.disabled(blocked || model.busy).padding(.vertical, 3)
                        }
                    }
                }
            }.listStyle(.inset)
            if !items.isEmpty {
                HStack {
                    Text("\(model.privacyChosen.count) selected").font(.callout)
                    Spacer()
                    Button("Clear Selection") { model.selection = [] }.disabled(model.selection.isEmpty || model.busy)
                    Button("Delete…") {
                        let signsOut = model.privacyChosen.contains { $0.title == "Cookies" }
                        pending = Confirmation(title: "Delete \(counted(model.privacyChosen.count, "item")) permanently?", message: "This can’t be undone, and the items do not go to Trash." + (signsOut ? " Deleting cookies signs you out of websites." : ""), button: "Delete") { model.removePrivacyItems() }
                    }.buttonStyle(.borderedProminent).disabled(model.privacyChosen.isEmpty || model.busy)
                }.padding(.bottom, 18)
            }
        }.padding(.horizontal, 26).confirm($pending)
    }
}

struct WiFiPanel: View {
    @ObservedObject var model: CareModel
    @State private var pending: Confirmation?
    @State private var search = ""
    var body: some View {
        let names = (model.networks ?? []).filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(model.networks == nil ? "Show Saved Networks" : "Refresh", systemImage: "wifi") { model.findNetworks() }.buttonStyle(.borderedProminent).disabled(model.busy)
                if model.networks != nil { TextField("Search networks", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260) }
            }
            if model.networks?.isEmpty == true { Text("No saved networks were found.").font(.callout).foregroundStyle(.secondary) }
            List(names, id: \.self) { name in
                Toggle(name, isOn: Binding(get: { model.selection.contains(name) }, set: { if $0 { model.selection.insert(name) } else { model.selection.remove(name) } })).disabled(model.busy).padding(.vertical, 3)
            }.listStyle(.inset)
            if model.networks?.isEmpty == false {
                HStack {
                    Text("\(model.selection.count) selected of \(model.networks?.count ?? 0). Keep the network you use now.").font(.callout)
                    Spacer()
                    Button("Clear Selection") { model.selection = [] }.disabled(model.selection.isEmpty || model.busy)
                    Button("Forget…") {
                        pending = Confirmation(title: "Forget \(counted(model.selection.count, "network"))?", message: "You need the password to join them again. Networks shared through iCloud Keychain may also disappear from your other devices. macOS will ask for an administrator password.", button: "Forget") { model.forgetNetworks() }
                    }.buttonStyle(.borderedProminent).disabled(model.selection.isEmpty || model.busy)
                }.padding(.bottom, 18)
            }
        }.padding(.horizontal, 26).confirm($pending)
    }
}

struct UpdatesPanel: View {
    @ObservedObject var model: CareModel
    @State private var pending: Confirmation?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Check for Updates", systemImage: "arrow.clockwise") { model.checkUpdates() }.buttonStyle(.borderedProminent).disabled(model.busy)
                if model.busy, model.isScanning { Button("Cancel") { model.cancel() } }
                Button("macOS Updates") { model.openControls(FeatureCatalog.all.first { $0.id == "applications.macos" }) }
            }
            Text("This is the only feature that uses the internet. It sends App Store app identifiers to Apple and contacts each developer’s own update address.").font(.caption).foregroundStyle(.secondary)
            if let report = model.updateReport {
                Text(report.updates.isEmpty ? "No updates found" : "\(counted(report.updates.count, "update")) found").font(.headline)
                Text("\(report.checked) apps checked. \(report.unsupported.count) apps have no update source PulseCare can read\(report.failed.isEmpty ? "." : ", and \(report.failed.count) did not answer.")").font(.caption).foregroundStyle(.secondary)
                List {
                    ForEach(report.updates) { update in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) { Text(update.name).font(.callout.weight(.medium)); Text("\(update.current) → \(update.latest) • \(update.source.rawValue)").font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            switch update.source {
                            case .appStore: Button("Open App Store") { model.install(update) }
                            case .developer: Button("Open App") { model.install(update) }
                            case .homebrew: Button("Update…") { pending = Confirmation(title: "Update \(update.name) with Homebrew?", message: "Quit the app first. Homebrew downloads the new version and replaces the current one.", button: "Update", destructive: false) { model.install(update) } }.disabled(model.busy)
                            }
                        }.padding(.vertical, 4)
                    }
                    if !report.failed.isEmpty { DisclosureGroup("Did not answer (\(report.failed.count))") { Text(report.failed.joined(separator: ", ")).font(.caption).textSelection(.enabled) } }
                    if !report.unsupported.isEmpty { DisclosureGroup("Check these in the app itself (\(report.unsupported.count))") { Text(report.unsupported.joined(separator: ", ")).font(.caption).textSelection(.enabled) } }
                }.listStyle(.inset)
            } else { Spacer() }
        }.padding(.horizontal, 26).confirm($pending)
    }
}

struct HealthPanel: View {
    @ObservedObject var model: CareModel
    @State private var live = false
    @State private var pending: Confirmation?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Toggle("Update live", isOn: $live).toggleStyle(.switch).help("Refreshes every 3 seconds while this screen is open.")
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise") { model.refreshHealth() }.disabled(model.busy || live)
                }
                if let h = model.health {
                    ForEach(HealthIssue.find(h, recentCPU: model.recentCPU)) { issue in
                        Label { VStack(alignment: .leading) { Text(issue.title).font(.callout.weight(.medium)); Text(issue.detail).font(.caption).foregroundStyle(.secondary) } } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 14)], spacing: 14) {
                        metric("Processor", String(format: "%.0f%%", h.cpuPercent), "in use now")
                        metric("Memory", displayBytes(h.usedMemory), "of \(displayBytes(h.physicalMemory)), estimated")
                        metric("Free storage", displayBytes(h.diskAvailable), "of \(displayBytes(h.diskTotal))")
                        metric("Download", model.networkRate.map { displayBytes($0.received) + "/s" } ?? "–", model.networkRate == nil ? "refresh again to measure" : "Wi-Fi and Ethernet")
                        metric("Upload", model.networkRate.map { displayBytes($0.sent) + "/s" } ?? "–", model.networkRate == nil ? "refresh again to measure" : "Wi-Fi and Ethernet")
                    }
                    Label(h.battery, systemImage: "battery.100percent").font(.callout)
                    Text("Busiest apps and processes").font(.headline)
                    VStack(spacing: 0) {
                        if h.topProcesses.isEmpty { Text(h.processes).font(.caption) }
                        ForEach(h.topProcesses) { process in
                            HStack {
                                Text(process.name).font(.callout).lineLimit(1).help(process.path)
                                Spacer()
                                Text(String(format: "%.1f%%", process.cpu)).font(.callout.monospacedDigit()).frame(width: 70, alignment: .trailing)
                                Text(displayBytes(process.memoryBytes)).font(.callout.monospacedDigit()).frame(width: 90, alignment: .trailing)
                                Menu("Quit") {
                                    Button("Quit") { model.quit(process, force: false) }
                                    Button("Force Quit…") { pending = Confirmation(title: "Force \(process.name) to quit?", message: "Unsaved changes are lost.", button: "Force Quit") { model.quit(process, force: true) } }
                                }.frame(width: 80).disabled(!process.canQuit).help(process.canQuit ? "" : "Part of macOS, owned by another user, or PulseCare itself.")
                            }.padding(.vertical, 6)
                            Divider()
                        }
                    }
                    Text("Captured \(h.captured.formatted(date: .omitted, time: .standard)).").font(.caption).foregroundStyle(.secondary)
                } else { Text("Refresh to read processor, memory, network, battery and storage use.").foregroundStyle(.secondary) }
                Divider()
                Toggle("Alert me about low storage, full memory, a busy processor or a low battery", isOn: Binding(get: { model.alertsOn }, set: { model.setAlerts($0) }))
                Text("Checks once a minute. PulseCare stays in the menu bar while this is on.").font(.caption).foregroundStyle(.secondary)
                Toggle("Open PulseCare when I log in", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
            }.padding(26)
        }
        .task(id: live) { if live { await model.monitor() } }
        .confirm($pending)
    }
    private func metric(_ title: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(title).font(.callout).foregroundStyle(.secondary); Text(value).font(.title2.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7); Text(detail).font(.caption).foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity, alignment: .leading).padding(16).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12)).accessibilityElement(children: .combine)
    }
}

/// The buttons under a list of Trash items, cloud files or simulators.
struct DirectActionBar: View {
    @ObservedObject var model: CareModel
    let action: DirectAction
    @State private var pending: Confirmation?
    var body: some View {
        let chosen = model.directChosen, bytes = chosen.reduce(Int64(0)) { $0 + $1.bytes }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(chosen.count) selected • \(displayBytes(bytes))").font(.callout)
                Spacer()
                Button("Clear Selection") { model.selection = [] }.disabled(chosen.isEmpty || model.busy)
                if model.canSelectAll { Button("Select All") { model.selectAll() }.disabled(model.busy) }
                switch action {
                case .deleteFromTrash:
                    Button("Delete Selected…") { ask("Delete \(counted(chosen.count, "item")) permanently?", "This can’t be undone.", "Delete") }.disabled(chosen.isEmpty || model.busy)
                    if model.report?.kind == .trash { Button("Empty Trash…") { model.prepareToEmptyTrash() }.buttonStyle(.borderedProminent).disabled(model.busy) }
                case .removeDownload:
                    Button("Remove Download…") { ask("Remove the local copy of \(counted(chosen.count, "file"))?", "The files stay in the cloud and download again when you open them. You need the internet to open them. Files that have not finished uploading are skipped.", "Remove Download") }.buttonStyle(.borderedProminent).disabled(chosen.isEmpty || model.busy)
                case .deleteSimulator:
                    Button("Delete Simulators…") { ask("Delete \(counted(chosen.count, "simulator")) permanently?", "Their apps and data are deleted too. This can’t be undone.", "Delete") }.buttonStyle(.borderedProminent).disabled(chosen.isEmpty || model.busy)
                }
            }.confirm($pending)
            if action == .deleteFromTrash {
                HStack {
                    Text("To keep an item, drag it out of Trash in Finder.").font(.caption).foregroundStyle(.secondary)
                    if model.trashLeftovers {
                        Spacer()
                        Button("Empty with Finder…") { pending = Confirmation(title: "Empty Trash with Finder?", message: "Finder permanently deletes everything in Trash on every connected disk, including items added since the scan. It may ask for an administrator password.", button: "Empty Trash") { model.emptyTrashWithFinder() } }.disabled(model.busy)
                    }
                }
            }
        }.padding(.horizontal, 26).padding(.bottom, 18)
            .confirm(Binding(get: { model.trashToEmpty.map { items in Confirmation(title: "Delete all \(items.count) items in Trash permanently?", message: "This can’t be undone. Items added to Trash after this message are kept.", button: "Empty Trash") { model.emptyTrash(items) } } }, set: { if $0 == nil { model.trashToEmpty = nil } }))
    }
    private func ask(_ title: String, _ message: String, _ button: String) { pending = Confirmation(title: title, message: message, button: button) { model.performDirectAction() } }
}
