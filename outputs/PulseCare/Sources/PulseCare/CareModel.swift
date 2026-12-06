import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PulseCore

@MainActor final class CareModel: ObservableObject {
    @Published var module: CareModule = .smart
    @Published var feature: Feature = FeatureCatalog.all[0]
    @Published var root: URL
    @Published var report: ScanReport?
    @Published var selection = Set<String>()
    @Published var busy = false
    @Published var message = ""
    @Published var query = ""
    @Published var snapshotNames: [String]?
    @Published var health: HealthSnapshot?
    @Published var localMail: LocalMailReport?
    @Published var localCloud: [LocalCloudProvider] = []
    @Published var recovering = false
    @Published var recoveryEntries: [RecoveryEntry] = []
    @Published var favorites = Set<String>()
    private let home: URL
    private let recoveryDirectory: URL
    private let preferences: UserDefaults
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, recoveryDirectory: URL? = nil, preferences: UserDefaults = .standard) {
        self.home = home
        self.root = home
        self.recoveryDirectory = recoveryDirectory ?? home.appendingPathComponent("Library/Application Support/PulseCare/Recovery")
        self.preferences = preferences
        self.favorites = Set(preferences.stringArray(forKey: "favorites") ?? [])
    }
    private var worker: Task<Void, Never>?
    private var generation = UUID()
    var isScanning: Bool { worker != nil }
    var features: [Feature] { FeatureCatalog.all.filter { $0.module == module } }
    var chosen: [Finding] { report?.findings.filter { selection.contains($0.id) && $0.recoverable } ?? [] }
    var selectedBytes: Int64 { chosen.reduce(0) { $0 + $1.bytes } }
    func navigate(_ module: CareModule) {
        guard !busy || isScanning else { return }
        cancel(); self.module = module
        feature = FeatureCatalog.all.first { $0.module == module }!
        report = nil; snapshotNames = nil; localMail = nil; localCloud = []; selection = []; message = ""; query = ""
        root = module == .applications ? URL(fileURLWithPath: "/Applications") : home
        if module == .clutter { root.appendPathComponent("Downloads") }
    }
    func choose(_ f: Feature) {
        guard !busy || isScanning else { return }
        cancel(); feature = f; report = nil; snapshotNames = nil; selection = []; message = ""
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
    }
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
        selection = []; report = nil; message = ""; busy = true
        let id = UUID(); generation = id; let root = root, home = home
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
        worker = Task {
            do {
                let scanTask = Task.detached(priority: .utility) {
                    if smartReview { return try await Scanner().smartReview(root: root) }
                    if kind == .appLeftovers { return try await Scanner().applicationLeftovers(applications: root, home: home) }
                    if kind == .appResources { return try await Scanner().applicationResources(app: root, home: home, includeBundle: includeBundle) }
                    return try await Scanner().scan(kind, root: root, targetCategories:categories)
                }
                let value = try await withTaskCancellationHandler(operation: { try await scanTask.value }, onCancel: { scanTask.cancel() })
                if generation == id { report = value }
            } catch is CancellationError { if generation == id { message = "Scan cancelled. No files were changed." } }
            catch { if generation == id { message = error.localizedDescription } }
            if generation == id { busy = false; worker = nil }
        }
    }
    func cancel() { guard worker != nil else { return }; worker?.cancel(); worker = nil; generation = UUID(); busy = false }
    func recoverSelected() {
        guard let report, !busy, !chosen.isEmpty else { return }
        let uninstalling = feature.id == "applications.uninstall"
        let items = uninstalling
            ? chosen.filter { !$0.snapshot.directory } + chosen.filter { $0.snapshot.directory }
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
        busy = true
        Task {
            let result = await Task.detached(priority: .utility) { () -> (Set<String>, [String]) in
                var completed = Set<String>(), errors: [String] = []
                do {
                    let store = try RecoveryStore(directory:recoveryDirectory)
                    for item in items {
                        if uninstalling && item.snapshot.directory && !errors.isEmpty {
                            errors.append("The app bundle stayed in place because one or more selected files could not be moved.")
                            continue
                        }
                        do { _ = try store.move(item.snapshot, allowedRoots: roots); completed.insert(item.id) }
                        catch { errors.append("\(item.path): \(error.localizedDescription)") }
                    }
                } catch { errors.append(error.localizedDescription) }
                return (completed, errors)
            }.value
            selection.subtract(result.0)
            self.report = report.removingFindings(withIDs: result.0)
            if !result.0.isEmpty && result.1.isEmpty { loadRecovery() }
            message = "Moved \(result.0.count) items to Recovery. Storage is reclaimed only after you move them to Trash and empty it.\n" + result.1.joined(separator: "\n")
            busy = false
        }
    }
    func loadRecovery() {
        do { recoveryEntries = try RecoveryStore(directory:recoveryDirectory).entries(); recovering = true }
        catch { message = error.localizedDescription }
    }
    func restore(_ entry: RecoveryEntry) {
        do { try RecoveryStore(directory:recoveryDirectory).restore(entry); recoveryEntries.removeAll { $0.id == entry.id } }
        catch { message = error.localizedDescription }
    }
    func trash(_ entry: RecoveryEntry) {
        do {
            let store = try RecoveryStore(directory:recoveryDirectory), url = store.directory.appendingPathComponent(entry.id)
            NSWorkspace.shared.recycle([url]) { _, error in
                Task { @MainActor in
                    if let error { self.message = error.localizedDescription }
                    else { self.recoveryEntries.removeAll { $0.id == entry.id } }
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
        Task { health = await HealthSnapshot.capture(); busy = false }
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
        Task { do { message = try await action.run(); if message.isEmpty { message = "\(action.title) completed." } } catch { message = error.localizedDescription }; busy = false }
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
