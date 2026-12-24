import SwiftUI
import AppKit
import ServiceManagement
import UserNotifications
import PulseCore

extension CareModel {
    /// Runs one piece of work off the main thread. Only work that changes nothing should be cancellable.
    private func perform<T: Sendable>(_ status: String, cancellable: Bool = false, _ work: @escaping @Sendable () async throws -> T, then: @escaping @MainActor (T) -> Void) {
        guard !busy else { return }
        busy = true; message = status
        let id = UUID(); generation = id
        let task = Task {
            let result: Result<T, Error>
            do {
                let inner = Task.detached(priority: .utility, operation: work)
                result = .success(try await withTaskCancellationHandler(operation: { try await inner.value }, onCancel: { if cancellable { inner.cancel() } }))
            } catch { result = .failure(error) }
            guard generation == id else { return }
            busy = false; worker = nil; message = ""
            switch result {
            case .success(let value): then(value)
            case .failure(let error): message = error is CancellationError ? "Cancelled." : error.localizedDescription
            }
        }
        if cancellable { worker = task }
    }

    // MARK: Trash, cloud and simulators
    var directAction: DirectAction? { report.flatMap { DirectAction($0.kind) } }
    var directChosen: [Finding] { directAction == nil ? [] : report?.findings.filter { selection.contains($0.id) } ?? [] }
    func isSelectable(_ finding: Finding) -> Bool { finding.recoverable || directAction != nil }

    func performDirectAction() {
        guard let action = directAction, !busy, !directChosen.isEmpty else { return }
        let items = directChosen.map(\.snapshot), home = home
        perform("Working on \(counted(items.count, "item"))…") { () -> ([String], [String]) in
            var done: [String] = [], errors: [String] = []
            for item in items {
                do { try action.perform(item, home: home); done.append(item.path) }
                catch { errors.append("\(URL(fileURLWithPath: item.path).lastPathComponent): \(error.localizedDescription)") }
            }
            return (done, errors)
        } then: { [self] done, errors in
            drop(Set(done))
            logRemoval(action == .deleteFromTrash ? "Deleted from Trash" : action == .removeDownload ? "Removed local copy" : "Deleted simulator", done)
            let summary: String
            switch action {
            case .deleteFromTrash: summary = "Permanently deleted \(done.count) of \(items.count) items."; forgetTrashed(Set(done))
            case .removeDownload: summary = "Removed the local copy of \(done.count) of \(items.count) files. They stay in the cloud."
            case .deleteSimulator: summary = "Deleted \(done.count) of \(items.count) simulators."
            }
            message = ([summary] + errors).joined(separator: "\n")
        }
    }
    /// Reads the Trash first, so the confirmation shows and deletes one exact list.
    func prepareToEmptyTrash() {
        let home = home
        perform("Reading Trash…") { try TrashBin.items(home: home) } then: { [self] items in
            if items.isEmpty { message = "Trash is already empty." } else { trashToEmpty = items }
        }
    }
    func emptyTrash(_ items: [URL]) {
        trashToEmpty = nil; let home = home
        perform("Emptying Trash…") { TrashBin.empty(items, home: home) } then: { [self] result in
            drop(Set(result.deleted)); forgetTrashed(Set(result.deleted))
            trashLeftovers = !result.failures.isEmpty
            logRemoval("Emptied Trash", result.deleted)
            message = (["Permanently deleted \(result.deleted.count) of \(items.count) items."] + result.failures).joined(separator: "\n")
        }
    }
    func emptyTrashWithFinder() {
        perform("Asking Finder to empty Trash…") { try TrashBin.emptyWithFinder() } then: { [self] in
            dropTrashResults(); trashLeftovers = false; message = "Finder emptied the Trash. Scan again to check."
        }
    }
    private func forgetTrashed(_ paths: Set<String>) {
        guard let store = try? RecoveryStore(directory: recoveryDirectory) else { return }
        try? store.forget(trashed: paths); trashRecords = (try? store.trashRecords()) ?? trashRecords
    }

    // MARK: Privacy
    nonisolated static func isRunning(_ bundle: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty }
    var privacyChosen: [PrivacyItem] { (privacyItems ?? []).filter { selection.contains($0.id) } }
    func findPrivacyItems() {
        let home = home; selection = []
        perform("Looking for browsing traces…", cancellable: true) { PrivacyData.find(home: home) } then: { [self] in privacyItems = $0 }
    }
    func removePrivacyItems() {
        let items = privacyChosen, home = home
        guard !items.isEmpty else { return }
        perform("Deleting \(counted(items.count, "item"))…") { () -> ([String], [PrivacyItem]) in
            var errors: [String] = []
            for item in items {
                do { try PrivacyData.remove(item, home: home, isRunning: Self.isRunning) }
                catch { errors.append(error.localizedDescription) }
            }
            return (errors, PrivacyData.find(home: home))
        } then: { [self] errors, remaining in
            selection = []; privacyItems = remaining
            logRemoval("Deleted browsing traces", items.filter { item in !remaining.contains { $0.id == item.id } }.map(\.id))
            message = (["Deleted \(items.count - errors.count) of \(items.count) items."] + errors).joined(separator: "\n")
        }
    }

    // MARK: Wi-Fi
    func findNetworks() {
        selection = []
        perform("Reading saved networks…", cancellable: true) { try WiFiNetworks.saved(run: SystemCommand.run)?.names ?? [] } then: { [self] in networks = $0 }
    }
    func forgetNetworks() {
        let names = (networks ?? []).filter(selection.contains)
        guard !names.isEmpty else { return }
        perform("Waiting for administrator approval…") { try WiFiNetworks.forget(names) } then: { [self] left in
            networks?.removeAll { names.contains($0) && !left.contains($0) }; selection = []
            logRemoval("Forgot Wi-Fi networks", names.filter { !left.contains($0) })
            message = "Removed \(names.count - left.count) of \(names.count) networks." + (left.isEmpty ? "" : " macOS kept: \(left.joined(separator: ", ")).")
        }
    }

    // MARK: Security and updates
    func checkSecurity() {
        Task { securityChecks = await Task.detached(priority: .utility) { SecurityOverview.checks(run: SystemCommand.run) }.value }
    }
    func turnOnFirewall() {
        perform("Waiting for administrator approval…") { try SecurityOverview.turnOnFirewall(); return SecurityOverview.checks(run: SystemCommand.run) } then: { [self] in
            securityChecks = $0
            message = $0.first { $0.id == "firewall" }?.state == .good ? "The firewall is on." : "macOS did not turn the firewall on. Use System Settings > Network > Firewall."
        }
    }
    func checkUpdates() {
        let folders = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        perform("Checking for app updates online…", cancellable: true) { await AppUpdates.check(folders: folders) } then: { [self] in updateReport = $0 }
    }
    func install(_ update: AppUpdate) {
        switch update.source {
        case .appStore: if let page = update.storePage { NSWorkspace.shared.open(page) }
        case .developer: if let app = update.app { NSWorkspace.shared.open(app); message = "Opened \(update.name). Use its Check for Updates command." }
        case .homebrew:
            perform("Homebrew is updating \(update.name). This can take several minutes…") { try AppUpdates.upgradeWithHomebrew(update) } then: { [self] _ in
                updateReport?.updates.removeAll { $0.id == update.id }; message = "Homebrew updated \(update.name)."
            }
        }
    }

    // MARK: Monitoring
    func record(_ snapshot: HealthSnapshot) {
        if let last = health {
            networkRate = snapshot.network.rate(since: last.network, seconds: snapshot.captured.timeIntervalSince(last.captured))
        }
        health = snapshot
        recentCPU = Array((recentCPU + [snapshot.cpuPercent]).suffix(60))
    }
    /// Updates only while the Health screen is open. The screen's own task stops it.
    func monitor() async {
        while !Task.isCancelled {
            record(await HealthSnapshot.capture())
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }
    func quit(_ process: ProcessUsage, force: Bool) {
        do {
            guard process.canQuit, process.isSameProgram else { throw ActionError("\(process.name) is no longer running. Refresh the list.") }
            if let app = NSRunningApplication(processIdentifier: process.pid), app.bundleURL != nil {
                message = (force ? app.forceTerminate() : app.terminate()) ? "Asked \(process.name) to quit." : "\(process.name) did not accept the request."
            } else { try process.signal(force: force); message = "Asked \(process.name) to quit." }
        } catch { message = error.localizedDescription }
    }
    func setAlerts(_ on: Bool) {
        guard on else { alertsOn = false; preferences.set(false, forKey: "healthAlerts"); alertTask?.cancel(); alertTask = nil; return }
        Task {
            let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            guard allowed else { message = "Allow notifications for PulseCare in System Settings > Notifications, then turn alerts on again."; alertsOn = false; return }
            // Alerts only work while PulseCare is running, so it has to stay in the menu bar.
            preferences.set(true, forKey: "healthAlerts"); preferences.set(true, forKey: "keepMenu"); startAlerts()
        }
    }
    func startAlerts() {
        alertsOn = true; alertTask?.cancel()
        alertTask = Task { [weak self] in
            var sent: [String: Date] = [:], cpu: [Double] = []
            while !Task.isCancelled {
                let snapshot = await HealthSnapshot.capture(); cpu = Array((cpu + [snapshot.cpuPercent]).suffix(3))
                guard self != nil else { return }
                for issue in HealthIssue.due(HealthIssue.find(snapshot, recentCPU: cpu), lastSent: sent, now: Date()) {
                    sent[issue.id] = Date()
                    let content = UNMutableNotificationContent(); content.title = issue.title; content.body = issue.detail
                    try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "pulsecare.\(issue.id)", content: content, trigger: nil))
                }
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }
    var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }
    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            if on, !opensAtLogin { message = "Approve PulseCare in System Settings > General > Login Items." }
        } catch { message = error.localizedDescription }
        objectWillChange.send()
    }

    // MARK: Full Disk Access
    /// The Trash exists for every user and is protected, so being unable to list it means access is missing.
    var lacksFullDiskAccess: Bool {
        // Opening is enough to know; listing a large Trash on every redraw would be slow.
        guard let folder = opendir(home.appendingPathComponent(".Trash").path) else { return errno == EPERM || errno == EACCES }
        closedir(folder); return false
    }
    func openFullDiskAccess() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) }

    // MARK: Before moving to Trash
    var moveConfirmation: String {
        lacksFullDiskAccess ? "Put Back needs Full Disk Access, which is off. If you move these now, you would have to drag them back from Trash yourself. To change that, open Settings, turn it on for PulseCare, then reopen it.\n\n" + moveDetails : moveDetails
    }
    private var moveDetails: String {
        if feature.scan == .backups {
            return "Make sure the backup is idle and you have another copy. Emptying Trash permanently removes the selected backup."
        }
        if feature.scan == .chatAttachments || feature.scan == .mailAttachments {
            return "Quit the owning app first. These files may be the only local copies. Recovery lists where each file came from."
        }
        if feature.scan == .deepCaches {
            return "Quit the apps that own these cache files first. Recovery lists where each file came from."
        }
        if feature.id == "applications.uninstall" {
            let bundleCount = chosen.filter { $0.snapshot.directory }.count
            let fileCount = chosen.count - bundleCount
            return "Selected: \(bundleCount) app bundle and \(fileCount) associated files. PulseCare moves the app first. If the app needs administrator access, Finder asks for your password. If the app can’t be moved, its files stay where they are. Recovery lists where each item came from."
        }
        return "Recovery lists where each item came from. Space is reclaimed when you empty Trash."
    }
}
