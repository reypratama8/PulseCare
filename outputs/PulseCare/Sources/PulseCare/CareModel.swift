import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PulseCore

@MainActor final class CareModel: ObservableObject {
    @Published var module: CareModule = .smart
    @Published var feature: Feature = FeatureCatalog.all[0]
    @Published var root: URL
    @Published var report: ScanReport? { didSet { regroup(); recount() } }
    /// Cleanup results by app or tool folder; empty for other scans.
    private(set) var groups: [FindingGroup] = []
    @Published var selection = Set<String>() { didSet { recount() } }
    // Kept rather than recomputed: a scan can hold hundreds of thousands of results.
    private(set) var chosen: [Finding] = []
    private(set) var selectedBytes: Int64 = 0
    @Published var busy = false
    @Published var message = ""
    @Published private(set) var work: WorkProgress?
    @Published private(set) var stopping = false
    /// Filters the results on screen, and what Select All selects.
    @Published var search = ""
    /// Finished scans of other features, oldest first, so coming back does not mean scanning again.
    private struct SavedScan { let feature: Feature, root: URL, report: ScanReport, groups: [FindingGroup]?, selection: Set<String> }
    private var saved: [SavedScan] = []
    private var savedGroups: [FindingGroup]?
    private var mover: Task<Void, Never>?
    @Published var query = ""
    @Published var snapshotNames: [String]?
    @Published var health: HealthSnapshot?
    @Published var localMail: LocalMailReport?
    @Published var localCloud: [LocalCloudProvider] = []
    @Published var recovering = false
    @Published var recoveryEntries: [RecoveryEntry] = []
    @Published var trashRecords: [TrashRecord] = []
    @Published var favorites = Set<String>()
    /// Paths you asked PulseCare never to touch.
    @Published var excluded: [String] = []
    /// What was removed for good, newest first.
    @Published var removals: [RecoveryStore.Removal] = []
    var runningApps: () -> [(id: String, name: String)] = {
        NSWorkspace.shared.runningApplications.compactMap { app in app.bundleIdentifier.map { ($0, app.localizedName ?? $0) } }
    }
    var finderTrash: @Sendable (String) throws -> String = { try FinderTrash.move($0) }
    var needsAdministrator: @Sendable (String) -> Bool = { ((try? FileManager.default.attributesOfItem(atPath: $0))?[.ownerAccountID] as? NSNumber)?.uint32Value != getuid() }
    @Published var trashToEmpty: [URL]?
    @Published var trashLeftovers = false
    @Published var privacyItems: [PrivacyItem]?
    @Published var networks: [String]?
    @Published var securityChecks: [SecurityCheck] = []
    @Published var updateReport: UpdateReport?
    @Published var networkRate: (received: Int64, sent: Int64)?
    @Published var recentCPU: [Double] = []
    @Published var alertsOn = false
    var alertTask: Task<Void, Never>?
    let home: URL
    let recoveryDirectory: URL
    let preferences: UserDefaults
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, recoveryDirectory: URL? = nil, preferences: UserDefaults = .standard) {
        self.home = home
        self.root = home
        self.recoveryDirectory = recoveryDirectory ?? home.appendingPathComponent("Library/Application Support/PulseCare/Recovery")
        self.preferences = preferences
        self.favorites = Set(preferences.stringArray(forKey: "favorites") ?? [])
        self.excluded = preferences.stringArray(forKey: "excludedPaths") ?? []
        if preferences.bool(forKey: "healthAlerts") { self.startAlerts() }
    }
    var worker: Task<Void, Never>?
    var generation = UUID()
    var isScanning: Bool { worker != nil }
    var features: [Feature] { FeatureCatalog.all.filter { $0.module == module } }
    /// Keeps the results on screen for when you come back. Only a few, because one scan can hold hundreds of thousands of files.
    private func setAside() {
        guard let report else { return }
        saved.removeAll { $0.feature.id == feature.id }
        saved = saved.suffix(3) + [SavedScan(feature: feature, root: root, report: report, groups: groups, selection: selection)]
    }
    private func bringBack() {
        guard let index = saved.firstIndex(where: { $0.feature.id == feature.id }) else { return }
        let scan = saved.remove(at: index)
        root = scan.root; savedGroups = scan.groups; report = scan.report; selection = scan.selection
    }
    private func updateSaved(_ change: (ScanReport) -> ScanReport) {
        saved = saved.map { scan in
            let report = change(scan.report)
            guard report.findings.count != scan.report.findings.count else { return scan }
            // Grouped again when it is next shown.
            return SavedScan(feature: scan.feature, root: scan.root, report: report, groups: nil, selection: scan.selection.intersection(report.findings.map(\.id)))
        }
    }
    /// Takes items that are gone out of every result list.
    func drop(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        selection.subtract(ids)
        report = report?.removingFindings(withIDs: ids)
        updateSaved { $0.removingFindings(withIDs: ids) }
    }
    func dropTrashResults() { report = nil; selection = []; saved.removeAll { [.trash, .externalTrash].contains($0.report.kind) } }

    /// Starts the progress view. The returned function may be called from any thread.
    func beginWork(_ first: ScanProgress, id: UUID, expected: Int? = nil) -> @Sendable (ScanProgress) -> Void {
        generation = id; work = WorkProgress(first, expected: expected)
        return { [weak self] value in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.work?.update(value)
            }
        }
    }
    var canStop: Bool { mover != nil }
    func stop() { guard let mover else { return }; stopping = true; mover.cancel() }
    private func endMove() { mover = nil; stopping = false; work = nil; busy = false }

    private func matches(_ text: String...) -> Bool {
        let wanted = search.trimmingCharacters(in: .whitespaces)
        return wanted.isEmpty || text.contains { $0.localizedCaseInsensitiveContains(wanted) }
    }
    private func local(_ path: String) -> String { report.map { path.hasPrefix($0.root) ? String(path.dropFirst($0.root.count)) : path } ?? path }
    func shownGroups(in category: String? = nil) -> [FindingGroup] {
        groups.filter { (category == nil || $0.category == category) && matches(local($0.folder), $0.category) }
    }
    func shownFindings(in category: String? = nil) -> [Finding] {
        guard let report else { return [] }
        if category == nil && search.isEmpty { return report.findings }
        return report.findings.filter { (category == nil || $0.category == category) && matches($0.title(in: report.kind), local($0.path), $0.category) }
    }
    private func regroup() {
        if let ready = savedGroups { groups = ready; savedGroups = nil; return }
        groups = report.map { $0.kind == .cleanup ? FindingGroup.make($0.findings, root: $0.root) : [] } ?? []
    }
    private func recount() {
        chosen = selection.isEmpty ? [] : report?.findings.filter { selection.contains($0.id) && $0.recoverable } ?? []
        selectedBytes = chosen.reduce(0) { $0 + $1.bytes }
    }
    enum Tick { case none, some, all }
    func ticked(_ group: FindingGroup) -> Tick {
        let ids = group.selectableIDs
        if !ids.isEmpty && ids.allSatisfy(selection.contains) { return .all }
        return ids.contains(where: selection.contains) ? .some : .none
    }
    func toggle(_ group: FindingGroup) {
        guard !busy else { return }
        if ticked(group) == .all { selection.subtract(group.selectableIDs) } else { selection.formUnion(group.selectableIDs) }
    }
    /// One line per cause, so thousands of files blocked by one app do not bury everything else.
    nonisolated static func summary(of failures: [(String, String)]) -> [String] {
        var order: [String] = [], paths: [String: [String]] = [:]
        for (path, reason) in failures {
            if paths[reason] == nil { order.append(reason) }
            paths[reason, default: []].append(path)
        }
        let lines = order.prefix(20).map { reason in
            let found = paths[reason]!
            return found.count == 1 ? "\(found[0]): \(reason)" : "\(found.count) items: \(reason) For example \(found[0])"
        }
        return order.count > 20 ? lines + ["And \(order.count - 20) more kinds of problem."] : lines
    }
    func putBackAll(_ record: TrashRecord) {
        guard !busy else { return }
        let originals = record.items.filter(\.canPutBack).map(\.original), directory = recoveryDirectory
        busy = true; message = ""
        let report = beginWork(ScanProgress(title: "Putting files back", total: originals.count), id: UUID())
        mover = Task {
            do {
                let job = Task.detached(priority: .utility) { () -> (tried: Int, failures: [(String, String)]) in
                    var tried = originals.count, sent = Date()
                    let failures = try RecoveryStore(directory: directory).putBack(originals, from: record.id) { index in
                        if Task.isCancelled { tried = index; return false }
                        if Date().timeIntervalSince(sent) > 0.2 { sent = Date(); report(ScanProgress(title: "Putting files back", done: index, total: originals.count)) }
                        return true
                    }
                    return (tried, failures.map { failure in
                        let denied = (failure.error as? POSIXError).map { [.EPERM, .EACCES].contains($0.code) } ?? false
                        return (failure.path, denied ? "macOS did not allow it. Give PulseCare Full Disk Access." : failure.error.localizedDescription)
                    })
                }
                let result = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                trashRecords = try RecoveryStore(directory: directory).trashRecords()
                let summary = "Put back \((result.tried - result.failures.count).formatted()) of \(counted(originals.count, "item"))."
                message = ([result.tried < originals.count ? "Stopped. " + summary + " The rest are still in Trash." : summary] + Self.summary(of: result.failures)).joined(separator: "\n")
            } catch { message = error.localizedDescription }
            endMove()
        }
    }
    /// Apps and device backups are chosen one at a time, because a bulk move there is rarely intended.
    var canSelectAll: Bool { ![.applications, .backups, .simulatorDevices].contains(feature.scan) }
    func selectAll(in category: String? = nil) {
        guard let report, canSelectAll, !busy else { return }
        if report.kind == .cleanup { selection = shownGroups(in: category).reduce(into: selection) { $0.formUnion($1.selectableIDs) }; return }
        selection.formUnion(shownFindings(in: category).lazy.filter { self.isSelectable($0) && $0.category != "Git worktree" }.map(\.id))
    }
    func navigate(_ module: CareModule) {
        guard !busy || isScanning else { return }
        cancel(); setAside(); self.module = module
        feature = saved.last { $0.feature.module == module }?.feature ?? FeatureCatalog.all.first { $0.module == module }!
        report = nil; snapshotNames = nil; localMail = nil; localCloud = []; selection = []; message = ""; query = ""; search = ""; clearPanels()
        root = module == .applications ? URL(fileURLWithPath: "/Applications") : home
        if module == .clutter { root.appendPathComponent("Downloads") }
        bringBack()
    }
    func choose(_ f: Feature) {
        guard !busy || isScanning else { return }
        cancel(); setAside(); feature = f; report = nil; snapshotNames = nil; selection = []; message = ""; search = ""; clearPanels()
        if f.module != .email && f.id != "cleanup.mailtrash" { localMail = nil }
        if f.module != .cloud { localCloud = [] }
        if f.scan == .systemCaches || f.scan == .systemLogs || f.scan == .deletedUsers || f.scan == .periodicJobs || f.scan == .sharedLaunchJobs { root = URL(fileURLWithPath: "/") }
        else if f.scan == .externalTrash { root = URL(fileURLWithPath: "/Volumes") }
        else if f.scan == .languages || f.scan == .universalBinaries { root = URL(fileURLWithPath: "/Applications") }
        else if f.scan == .appIntegrity { root = URL(fileURLWithPath: "/Applications") }
        else if f.module == .cleanup { root = home }
        if f.module == .applications {
            switch f.scan {
            case .plugins?: root = home
            case .installers?: root = home.appendingPathComponent("Downloads")
            case .appLeftovers?: root = URL(fileURLWithPath: "/Applications")
            default: root = URL(fileURLWithPath:"/Applications")
            }
        }
        bringBack()
    }
    private func clearPanels() { privacyItems = nil; networks = nil; trashToEmpty = nil; trashLeftovers = false }
    func chooseFolder() {
        guard !busy else { return }
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        if feature.scan == .documentVersions { panel.canChooseFiles = true; panel.canChooseDirectories = false }
        if feature.scan == .appResources { panel.canChooseFiles = true; panel.allowedContentTypes = [.applicationBundle]; panel.treatsFilePackagesAsDirectories = false }
        panel.allowsMultipleSelection = false; panel.directoryURL = root
        if panel.runModal() == .OK, let url = panel.url { cancel(); root = url; report = nil; selection = [] }
    }
    func scan() {
        guard let kind = feature.scan, !busy else { return }
        if kind == .documentVersions && ((try? FileSnapshot.capture(root).directory) != false) { message = "Choose a document first."; chooseFolder(); return }
        if kind == .appResources && root.pathExtension != "app" { message = "Choose an application bundle first."; chooseFolder(); return }
        selection = []; report = nil; message = ""; search = ""; busy = true
        let id = UUID(), root = root, home = home, sizeKey = "scanSize." + feature.id
        let last = preferences.dictionary(forKey: sizeKey), expected = last?["root"] as? String == root.path ? last?["files"] as? Int : nil
        let progress = beginWork(ScanProgress(title: "Starting the scan"), id: id, expected: expected)
        let categories: Set<String>?
        switch feature.id {
        case "cleanup.cache": categories = ["User caches"]
        case "cleanup.logs": categories = ["User logs"]
        case "cleanup.xcode": categories = ["Xcode derived data"]
        case "cleanup.ioslogs": categories = ["iOS logs"]
        case "cleanup.aijunk": categories = ["AI download cache","AI cache"]
        default: categories = nil
        }
        let includeBundle = feature.id == "applications.uninstall"
        let smartReview = feature.id == "smart.quick"
        if smartReview || kind == .securityReview { checkSecurity() }
        worker = Task {
            do {
                let scanTask = Task.detached(priority: .utility) {
                    try await ScanProgress.$handler.withValue(progress) {
                        if smartReview { return try await Scanner().smartReview(root: root) }
                        let limits = kind == .cleanup ? ScanLimits.complete : ScanLimits()
                        if kind == .appLeftovers { return try await Scanner().applicationLeftovers(applications: root, home: home) }
                        if kind == .appResources { return try await Scanner().applicationResources(app: root, home: home, includeBundle: includeBundle) }
                        return try await Scanner().scan(kind, root: root, limits: limits, targetCategories:categories)
                    }
                }
                let value = try await withTaskCancellationHandler(operation: { try await scanTask.value }, onCancel: { scanTask.cancel() })
                if generation == id {
                    report = withoutExcluded(value)
                    if let walked = work?.walked, walked > 0, !value.partial { preferences.set(["root": root.path, "files": walked] as [String: Any], forKey: sizeKey) }
                }
            } catch is CancellationError { if generation == id { message = "Scan cancelled. No files were changed." } }
            catch { if generation == id { message = error.localizedDescription } }
            if generation == id { busy = false; worker = nil; work = nil }
        }
    }
    private func withoutExcluded(_ report: ScanReport) -> ScanReport {
        report.removingFindings(withIDs: Set(report.findings.filter { Exclusions.hides($0.path, recoverable: $0.recoverable, kind: report.kind, by: excluded) }.map(\.id)))
    }
    func neverTouch(_ path: String) {
        guard !excluded.contains(path) else { return }
        excluded.append(path); preferences.set(excluded, forKey: "excludedPaths")
        report = report.map(withoutExcluded); updateSaved(withoutExcluded)
        selection.formIntersection(report?.findings.map(\.id) ?? [])
    }
    func allowAgain(_ path: String) {
        excluded.removeAll { $0 == path }; preferences.set(excluded, forKey: "excludedPaths")
    }
    func putBack(_ item: TrashRecord.Item, from record: TrashRecord) {
        do {
            let store = try RecoveryStore(directory: recoveryDirectory)
            try store.putBack(item.original, from: record.id)
            trashRecords = try store.trashRecords()
            message = "Put back \(item.original)."
        } catch let error as POSIXError where [.EPERM, .EACCES].contains(error.code) {
            message = "macOS did not allow it. Give PulseCare Full Disk Access, or use Show in Finder and drag it back."
        } catch { message = error.localizedDescription }
    }
    func cancel() { guard worker != nil else { return }; worker?.cancel(); worker = nil; generation = UUID(); busy = false; work = nil; message = "" }
    func recoverSelected(toTrash: Bool = false) {
        guard let report, !busy, !chosen.isEmpty else { return }
        let uninstalling = feature.id == "applications.uninstall"
        let items = uninstalling
            ? chosen.filter { $0.snapshot.directory } + chosen.filter { !$0.snapshot.directory }
            : chosen
        let recoveryDirectory = recoveryDirectory
        let reportRoot = URL(fileURLWithPath: report.root)
        let roots = uninstalling
            ? [reportRoot, root.deletingLastPathComponent()] : [reportRoot]
        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleURL).map { $0.resolvingSymlinksInPath().path }
        let activePath = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        if items.contains(where: { running.contains($0.path) || $0.path == activePath }) { message = "Quit the selected applications before moving them."; return }
        let appPath = root.resolvingSymlinksInPath().path
        if feature.scan == .appResources && (running.contains(appPath) || appPath == activePath) { message = "Quit this application before moving its associated files."; return }
        if toTrash, feature.scan == .xcodeArchives || feature.scan == .xcodeDeviceSupport,
           NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == "com.apple.dt.Xcode" }) {
            message = "Quit Xcode before moving archives or device support folders."
            return
        }
        if toTrash, feature.scan == .mailAttachments,
           NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == "com.apple.mail" }) {
            message = "Quit Mail before moving downloaded attachments."
            return
        }
        busy = true; message = ""
        let title = toTrash ? "Moving to Trash" : "Moving to Recovery"
        let progress = beginWork(ScanProgress(title: title, total: items.count), id: UUID())
        let finderTrash = finderTrash, needsAdministrator = needsAdministrator, openApps = runningApps()
        mover = Task {
            let job = Task.detached(priority: .utility) { () -> (Set<String>, [String]) in
                var completed = Set<String>(), errors: [String] = [], trashed: [String: String] = [:], failures: [(String, String)] = []
                do {
                    let store = try RecoveryStore(directory: recoveryDirectory)
                    if uninstalling, items.first?.snapshot.directory == true {
                        let changed = items.filter { (try? FileSnapshot.capture(URL(fileURLWithPath: $0.path))) != $0.snapshot }
                        if !changed.isEmpty {
                            errors = changed.map { "\($0.path): \(CareError.changed.localizedDescription)" }
                            errors.append("Nothing was moved. The app bundle stayed in place because one or more selected files changed.")
                            return (completed, errors)
                        }
                    }
                    if toTrash, items.contains(where: { DevCaches.isGradle($0.path) }), DevCaches.isGradleRunning() {
                        return (completed, ["Gradle is running. Quit it or run \"gradle --stop\", then try again. Nothing was moved."])
                    }
                    var record = TrashRecord(originals: items.map(\.path))
                    for index in items.indices { record.items[index].remember(items[index].snapshot) }
                    if toTrash { try store.save(record) }
                    var sent = Date()
                    for (index, item) in items.enumerated() {
                        // Stopping between items keeps the record right: everything moved so far is saved below.
                        if Task.isCancelled { errors.append("Stopped. The other \(counted(items.count - index, "item")) stayed where they are."); break }
                        if Date().timeIntervalSince(sent) > 0.2 { sent = Date(); progress(ScanProgress(title: title, done: index, total: items.count)) }
                        do {
                            try item.verifyKeptCopy()
                            if !item.snapshot.directory, let owner = RunningApps.owner(of: item.path, running: openApps) {
                                failures.append((item.path, "Quit \(owner) first. It may be using this file."))
                                continue
                            }
                            if toTrash {
                                trashed[item.path] = try RecoveryStore.moveToTrash(item.snapshot, allowedRoots: roots)?.path
                            } else {
                                _ = try store.move(item.snapshot, allowedRoots: roots)
                            }
                            completed.insert(item.id)
                        }
                        catch {
                            var failure = error
                            if toTrash && uninstalling && item.snapshot.directory && needsAdministrator(item.path) {
                                do {
                                    trashed[item.path] = try finderTrash(item.path)
                                    guard !FileManager.default.fileExists(atPath: item.path) else { throw CareError.changed }
                                    completed.insert(item.id)
                                    continue
                                } catch { failure = error }
                            }
                            failures.append((item.path, failure.localizedDescription))
                            // The app goes first: if it cannot be moved, its settings and data must stay with it.
                            if uninstalling && item.snapshot.directory {
                                errors.append("None of its files were moved.")
                                break
                            }
                        }
                    }
                    if toTrash {
                        record.items = record.items.filter { completed.contains($0.original) }
                        for index in record.items.indices { record.items[index].trashed = trashed[record.items[index].original] }
                        // If this update fails, the first save still holds every original path.
                        if record.items.isEmpty { try? store.remove(record) } else { try? store.save(record) }
                    }
                } catch { errors.append(error.localizedDescription) }
                return (completed, Self.summary(of: failures) + errors)
            }
            let result = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
            drop(result.0)
            if toTrash {
                let summary = result.0.isEmpty ? "No items were moved." : "Moved \(counted(result.0.count, "item")) to Trash. Recovery lists where each one came from."
                message = ([summary] + result.1).joined(separator: "\n")
                endMove()
                return
            }
            if !result.0.isEmpty && result.1.isEmpty { loadRecovery() }
            message = "Moved \(counted(result.0.count, "item")) to Recovery. Storage is reclaimed only after you move them to Trash and empty it.\n" + result.1.joined(separator: "\n")
            endMove()
        }
    }
    func loadRecovery() {
        do {
            let store = try RecoveryStore(directory:recoveryDirectory)
            recoveryEntries = try store.entries(); trashRecords = try store.trashRecords(); removals = (try? store.history()) ?? []; recovering = true
        }
        catch { message = error.localizedDescription }
    }
    func clearTrashRecords() {
        do {
            let store = try RecoveryStore(directory:recoveryDirectory)
            for record in trashRecords { try store.remove(record) }
            trashRecords = []
        } catch { message = error.localizedDescription }
    }
    func restore(_ entry: RecoveryEntry) {
        do { try RecoveryStore(directory:recoveryDirectory).restore(entry); recoveryEntries.removeAll { $0.id == entry.id } }
        catch { message = error.localizedDescription }
    }
    func trash(_ entry: RecoveryEntry) {
        do {
            let store = try RecoveryStore(directory:recoveryDirectory), url = store.directory.appendingPathComponent(entry.id)
            // The stored file is named by its ID, so without a record its name and folder would be lost in Trash.
            var record = TrashRecord(originals: [entry.original.path])
            record.items[0].remember(entry.original)
            try store.save(record)
            let saved = record
            NSWorkspace.shared.recycle([url]) { moved, error in
                Task { @MainActor in
                    let store = try? RecoveryStore(directory: self.recoveryDirectory)
                    if let error { self.message = error.localizedDescription; try? store?.remove(saved); return }
                    var saved = saved
                    saved.items[0].trashed = moved[url]?.path
                    try? store?.save(saved)
                    self.recoveryEntries.removeAll { $0.id == entry.id }
                    self.trashRecords.insert(saved, at: 0)
                }
            }
        } catch { message = error.localizedDescription }
    }
    func inspectSnapshots() {
        guard !busy else { return }
        busy = true
        Task {
            do {
                let output = try await Task.detached(priority: .utility) {
                    try SnapshotInventory.capture()
                }.value
                snapshotNames = output
                message = output.isEmpty ? "No local Time Machine snapshots were reported." : "Found \(output.count) local Time Machine snapshots."
            } catch { message = error.localizedDescription }
            busy = false
        }
    }
    func refreshHealth() {
        guard !busy else { return }; busy = true
        Task { record(await HealthSnapshot.capture()); busy = false }
    }
    func inspectLocalMail() {
        guard !busy else { return }; busy = true; message = "Reading the local Apple Mail index…"
        let home = home, id = UUID(); generation = id
        worker = Task {
            let readTask = Task.detached(priority: .utility) { Result { try LocalServices.inspectMail(home: home) } }
            let result = await withTaskCancellationHandler(operation: { await readTask.value }, onCancel: { readTask.cancel() })
            guard generation == id else { return }
            switch result {
            case .success(let report): self.localMail = report; self.message = report.warnings.joined(separator: "\n")
            case .failure(let error): self.message = error.localizedDescription
            }
            self.busy = false; self.worker = nil
        }
    }
    func inspectLocalCloud() {
        guard !busy else { return }; busy = true; message = "Inspecting local cloud folders…"
        let home = home, id = UUID(); generation = id
        worker = Task {
            let readTask = Task.detached(priority: .utility) { LocalServices.discoverCloud(home: home, isCancelled: { Task.isCancelled }) }
            let result = await withTaskCancellationHandler(operation: { await readTask.value }, onCancel: { readTask.cancel() })
            guard generation == id else { return }
            self.localCloud = result; self.busy = false; self.worker = nil
        }
    }
    func run(_ action: MaintenanceAction) {
        guard !busy else { return }; busy = true; message = "Running \(action.title)…"
        Task { do { message = try await action.run(); logRemoval("Ran maintenance", [action.title]); if message.isEmpty { message = "\(action.title) completed." } } catch { message = error.localizedDescription }; busy = false }
    }
    func logRemoval(_ action: String, _ items: [String]) {
        try? RecoveryStore(directory: recoveryDirectory).log(action, items: items)
    }
    func exportReport() {
        guard report != nil else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "PulseCare-scan.json"
        if panel.runModal() == .OK, let url = panel.url {
            do { try exportReport(to:url) }
            catch { message = error.localizedDescription }
        }
    }
    func exportReport(to url: URL) throws {
        guard let report else { return }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try encoder.encode(report).write(to:url,options:.atomic)
    }
    func toggleFavorite() {
        if favorites.contains(module.rawValue) { favorites.remove(module.rawValue) } else { favorites.insert(module.rawValue) }
        preferences.set(Array(favorites).sorted(), forKey: "favorites")
    }
    func drill(_ url: URL) { guard !busy else { return }; root = url; selection = []; report = nil; scan() }
    func openControls(_ feature: Feature? = nil) {
        let f = feature ?? self.feature
        let url: String
        if f.id.contains("macos") || f.id.contains("updat") { url = "x-apple.systempreferences:com.apple.Software-Update-Settings.extension" }
        else if f.id == "performance.snapshots" { url = "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension" }
        else if f.id == "performance.mail" { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mail.app")); return }
        else if f.id == "clutter.photos" { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app")); return }
        else if f.module == .cleanup || f.id == "performance.purgeable" { url = "x-apple.systempreferences:com.apple.settings.Storage" }
        else if f.module == .performance { url = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension" }
        else if f.id.contains("wifi") { url = "x-apple.systempreferences:com.apple.wifi-settings-extension" }
        else { url = "x-apple.systempreferences:com.apple.preference.security?Privacy" }
        if let target = URL(string: url) { NSWorkspace.shared.open(target) }
    }
}
