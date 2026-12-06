import Foundation
public enum CareModule: String, CaseIterable, Codable, Sendable, Identifiable {
    case smart, cleanup, protection, performance, applications, clutter, space, cloud, email, tools, assistant, dashboard
    public var id: String { rawValue }
    public var title: String { switch self {
    case .smart: return "Smart Care"
    case .cleanup: return "Cleanup"
    case .protection: return "Protection"
    case .performance: return "Performance"
    case .applications: return "Applications"
    case .clutter: return "My Clutter"
    case .space: return "Space Map"
    case .cloud: return "Cloud Storage"
    case .email: return "Email Cleanup"
    case .tools: return "My Tools"
    case .assistant: return "Assistant"
    case .dashboard: return "Health"
    } }
    public var symbol: String { switch self {
    case .smart: return "sparkles"
    case .cleanup: return "sparkle.magnifyingglass"
    case .protection: return "shield.lefthalf.filled"
    case .performance: return "speedometer"
    case .applications: return "app.badge"
    case .clutter: return "square.stack.3d.up"
    case .space: return "chart.pie"
    case .cloud: return "icloud"
    case .email: return "envelope"
    case .tools: return "wrench.and.screwdriver"
    case .assistant: return "text.bubble"
    case .dashboard: return "waveform.path.ecg"
    } }
}
public enum FeatureStatus: String, Codable, Sendable { case implemented, partial, reviewOnly, systemManaged, integrationRequired }
public struct Feature: Identifiable, Codable, Sendable {
    public let id: String
    public let module: CareModule
    public let title: String
    public let status: FeatureStatus
    public let scan: ScanKind?
    public let detail: String
}
public enum FeatureCatalog {
    public static let all: [Feature] = [
        Feature(id: "smart.quick", module: .smart, title: "Smart Care scan", status: .partial, scan: .cleanup, detail: "Review cleanup candidates and startup entries in one scan. Malware and update checks are unavailable."),
        Feature(id: "smart.security", module: .smart, title: "Security overview", status: .systemManaged, scan: .security, detail: "Opens macOS security controls; no malware-free verdict."),
        Feature(id: "smart.updates", module: .smart, title: "Vital updates", status: .integrationRequired, scan: nil, detail: "Requires an authenticated update catalog and signed installer pipeline."),
        Feature(id: "cleanup.deepcache", module: .cleanup, title: "Browser and app cache review", status: .implemented, scan: .deepCaches, detail: "Review cache sizes for selected browsers and Electron apps, default and numbered Chromium profiles, and sandboxed app containers. Findings are read-only."),
        Feature(id: "cleanup.devicesupport", module: .cleanup, title: "Xcode device support review", status: .implemented, scan: .xcodeDeviceSupport, detail: "List installed Xcode device support folders."),
        Feature(id: "cleanup.simulators", module: .cleanup, title: "Simulator device review", status: .implemented, scan: .simulatorDevices, detail: "List CoreSimulator device records without opening simulator data."),
        Feature(id: "cleanup.archives", module: .cleanup, title: "Xcode archive review", status: .implemented, scan: .xcodeArchives, detail: "List Xcode archives for review in Organizer."),
        Feature(id: "cleanup.firmware", module: .cleanup, title: "iOS firmware review", status: .implemented, scan: .firmware, detail: "Inventory locally downloaded IPSW firmware files."),
        Feature(id: "cleanup.cache", module: .cleanup, title: "User caches", status: .implemented, scan: .cleanup, detail: "Age-filtered cache files; review before removal."),
        Feature(id: "cleanup.logs", module: .cleanup, title: "User logs", status: .implemented, scan: .cleanup, detail: "Age-filtered logs."),
        Feature(id: "cleanup.systemcache", module: .cleanup, title: "Shared cache inspection", status: .implemented, scan: .systemCaches, detail: "Inspect readable files under /Library/Caches. Results include paths and sizes for review."),
        Feature(id: "cleanup.systemlogs", module: .cleanup, title: "System log inventory", status: .implemented, scan: .systemLogs, detail: "Inspect readable system log files and reveal them in Finder. Access errors are reported."),
        Feature(id: "cleanup.xcode", module: .cleanup, title: "Xcode derived data", status: .implemented, scan: .cleanup, detail: "Generated build artifacts older than seven days."),
        Feature(id: "cleanup.ioslogs", module: .cleanup, title: "iOS device logs", status: .implemented, scan: .cleanup, detail: "Developer device logs older than seven days."),
        Feature(id: "cleanup.backups", module: .cleanup, title: "Local iOS backup review", status: .implemented, scan: .backups, detail: "List local backup folders with device name, product, OS and backup date. Malformed metadata is reported."),
        Feature(id: "cleanup.versions", module: .cleanup, title: "Saved document versions", status: .implemented, scan: .documentVersions, detail: "Choose a document and inspect saved revisions reported by macOS. Restore through the owning application."),
        Feature(id: "cleanup.users", module: .cleanup, title: "Deleted user archive inventory", status: .implemented, scan: .deletedUsers, detail: "Inspect readable archives in /Users/Deleted Users and reveal them for review. Access errors are reported."),
        Feature(id: "cleanup.languages", module: .cleanup, title: "Language resource inventory", status: .implemented, scan: .languages, detail: "List localized resource directories inside selected applications for review."),
        Feature(id: "cleanup.binaries", module: .cleanup, title: "Universal executable inventory", status: .implemented, scan: .universalBinaries, detail: "Inspect Mach-O architecture headers and list executables with multiple architectures."),
        Feature(id: "cleanup.preferences", module: .cleanup, title: "Malformed preferences", status: .implemented, scan: .preferences, detail: "Parse local user preference files and flag malformed property lists for review. Files are left intact."),
        Feature(id: "cleanup.brokenlogin", module: .cleanup, title: "Broken login entries", status: .implemented, scan: .startup, detail: "Parse launch plists and check declared executable existence."),
        Feature(id: "cleanup.trash", module: .cleanup, title: "Trash storage review", status: .implemented, scan: .trash, detail: "Measure each top-level Trash item and folder. Reveal items in Finder for restore or emptying."),
        Feature(id: "cleanup.externaltrash", module: .cleanup, title: "External volume Trash review", status: .implemented, scan: .externalTrash, detail: "Measure top-level items in accessible external volumes’ per-user Trash folders. Read-only; use Finder to restore or empty items."),
        Feature(id: "cleanup.mailtrash", module: .cleanup, title: "Mail Trash review", status: .implemented, scan: nil, detail: "Review messages labeled Trash or Deleted in the local Apple Mail index. Read-only; make changes in Mail."),
        Feature(id: "cleanup.chat", module: .cleanup, title: "Chat attachment review", status: .partial, scan: .chatAttachments, detail: "Read-only file metadata for WhatsApp, WhatsApp Business, Telegram downloads, Messages, Signal and Zoom. Chat names, Telegram internal storage and deletion are not included."),
        Feature(id: "cleanup.attachments", module: .cleanup, title: "Mail download review", status: .implemented, scan: .mailAttachments, detail: "Inspect downloaded attachment formats, sizes and modification dates. Reveal the selected file in Finder."),
        Feature(id: "cleanup.aijunk", module: .cleanup, title: "Known local AI download caches", status: .partial, scan: .cleanup, detail: "Reviews Hugging Face and LM Studio cache folders. Agent-specific cache and log cleanup is not yet covered."),
        Feature(id: "cleanup.models", module: .cleanup, title: "Local model storage review", status: .implemented, scan: .aiModels, detail: "Identify GGUF, Safetensors, Ollama blobs and model metadata in local model folders. Shared model references need review before removal."),
        Feature(id: "protection.malware", module: .protection, title: "Local app integrity review", status: .partial, scan: .appIntegrity, detail: "Validate app code signatures and sealed resources across architectures using macOS. This is not malware detection and does not produce a malware-free verdict."),
        Feature(id: "protection.realtime", module: .protection, title: "Real-time malware protection", status: .integrationRequired, scan: nil, detail: "Requires an Endpoint Security entitlement, signed extension and live threat intelligence."),
        Feature(id: "protection.browser", module: .protection, title: "Browser privacy review", status: .partial, scan: .privacy, detail: "Inventory local Safari, Chrome, Firefox, Edge, Brave, Arc and Opera profile files without opening or modifying live databases. Use browser settings to clear data."),
        Feature(id: "protection.recent", module: .protection, title: "Recent activity", status: .systemManaged, scan: nil, detail: "Use application-specific history controls."),
        Feature(id: "protection.wifi", module: .protection, title: "Known Wi-Fi networks", status: .systemManaged, scan: nil, detail: "Manage through System Settings."),
        Feature(id: "protection.permissions", module: .protection, title: "Application permissions", status: .systemManaged, scan: nil, detail: "macOS controls TCC; no direct database writes."),
        Feature(id: "protection.camera", module: .protection, title: "Camera and microphone", status: .systemManaged, scan: nil, detail: "Open Privacy & Security."),
        Feature(id: "protection.automation", module: .protection, title: "Automation permissions", status: .systemManaged, scan: nil, detail: "Open Privacy & Security."),
        Feature(id: "protection.folders", module: .protection, title: "Folder permissions and Full Disk Access", status: .systemManaged, scan: nil, detail: "Open Privacy & Security."),
        Feature(id: "protection.recording", module: .protection, title: "Screen and input monitoring permissions", status: .systemManaged, scan: nil, detail: "Open Privacy & Security."),
        Feature(id: "performance.login", module: .performance, title: "Login launch-agent review", status: .partial, scan: .startup, detail: "Inspect readable user launch-agent plists and missing declared executables. Login Item registration and enable/disable state are managed by macOS."),
        Feature(id: "performance.sharedjobs", module: .performance, title: "Shared launch job review", status: .implemented, scan: .sharedLaunchJobs, detail: "Inspect system and shared launch agent and daemon declarations."),
        Feature(id: "performance.background", module: .performance, title: "Background items", status: .systemManaged, scan: nil, detail: "Open Login Items settings to review macOS-managed background items."),
        Feature(id: "performance.dns", module: .performance, title: "Flush DNS cache", status: .implemented, scan: nil, detail: "Explicit administrator-authorized system command."),
        Feature(id: "performance.spotlight", module: .performance, title: "Rebuild Spotlight index", status: .implemented, scan: nil, detail: "Explicit administrator-authorized system command."),
        Feature(id: "performance.verify", module: .performance, title: "Verify startup disk", status: .implemented, scan: nil, detail: "Read-only diskutil verifyVolume /."),
        Feature(id: "performance.snapshots", module: .performance, title: "Local Time Machine snapshot review", status: .implemented, scan: nil, detail: "List startup-volume local Time Machine snapshot names on demand. Manage their lifecycle with Time Machine."),
        Feature(id: "performance.periodic", module: .performance, title: "Scheduled launchd job review", status: .partial, scan: .periodicJobs, detail: "Inspect readable system, shared and user launchd plists that declare StartInterval or StartCalendarInterval. Apple periodic internals and runtime state are not included."),
        Feature(id: "performance.mail", module: .performance, title: "Mail indexing", status: .systemManaged, scan: nil, detail: "Use Mail mailbox rebuild."),
        Feature(id: "performance.ram", module: .performance, title: "Memory usage overview", status: .implemented, scan: nil, detail: "Report actual VM statistics and compressed memory estimates; no forced RAM purge."),
        Feature(id: "performance.purgeable", module: .performance, title: "Purgeable storage", status: .systemManaged, scan: nil, detail: "macOS manages purgeable space."),
        Feature(id: "performance.permissions", module: .performance, title: "Disk permissions", status: .systemManaged, scan: nil, detail: "Modern macOS protects the signed system volume."),
        Feature(id: "applications.inventory", module: .applications, title: "Application inventory", status: .implemented, scan: .applications, detail: "Read application bundle identifiers and versions. Bundle sizes are directory metadata, not recursive totals."),
        Feature(id: "applications.uninstall", module: .applications, title: "Uninstaller", status: .partial, scan: .appResources, detail: "Choose an app and review its bundle and exact bundle-ID files together before moving selected items to Recovery."),
        Feature(id: "applications.related", module: .applications, title: "Associated application files", status: .implemented, scan: .appResources, detail: "Choose an app bundle. Review exact bundle-ID preferences, caches, logs, support files and container contents. Shared/vendor-named resources remain excluded."),
        Feature(id: "applications.leftovers", module: .applications, title: "App leftovers", status: .partial, scan: .appLeftovers, detail: "Compare exact bundle IDs from installed apps with user preference, cache, log, support, container and saved-state paths. Candidates are read-only; ownership and continued use still require review."),
        Feature(id: "applications.updater", module: .applications, title: "Application updater", status: .integrationRequired, scan: nil, detail: "Open vendor feed/App Store; automatic signed update installation is not implemented."),
        Feature(id: "applications.unused", module: .applications, title: "App last-use review", status: .implemented, scan: .applications, detail: "Read Spotlight last-use metadata and identify apps last observed over 180 days ago. Missing metadata is shown as unknown."),
        Feature(id: "applications.legacy", module: .applications, title: "32-bit executable audit", status: .implemented, scan: .legacyBinaries, detail: "Inspect executable headers within the selected applications and report 32-bit-only Mach-O files."),
        Feature(id: "applications.plugins", module: .applications, title: "Audio plugin metadata", status: .implemented, scan: .plugins, detail: "Inspect local plugin bundle identifiers and versions for review in the owning audio application."),
        Feature(id: "applications.installers", module: .applications, title: "Unused installers", status: .implemented, scan: .installers, detail: "Find DMG, PKG, ISO and ZIP downloads for review."),
        Feature(id: "applications.macos", module: .applications, title: "macOS updates", status: .systemManaged, scan: nil, detail: "Open Software Update."),
        Feature(id: "clutter.large", module: .clutter, title: "Large files", status: .implemented, scan: .largeFiles, detail: "Files >=100 MiB; user-configurable in CLI limits."),
        Feature(id: "clutter.old", module: .clutter, title: "Old files", status: .implemented, scan: .oldFiles, detail: "Last-access date older than 180 days is a hint, not proof of disuse."),
        Feature(id: "clutter.duplicates", module: .clutter, title: "Exact duplicates", status: .implemented, scan: .duplicates, detail: "Size grouping, streaming SHA-256 and byte comparison; preserve one copy."),
        Feature(id: "clutter.similar", module: .clutter, title: "Similar photos", status: .implemented, scan: .similarImages, detail: "Perceptual difference hashes; suggestions only, no automatic selection."),
        Feature(id: "clutter.downloads", module: .clutter, title: "Downloads", status: .implemented, scan: .downloads, detail: "Review downloads without reading browser databases."),
        Feature(id: "clutter.slack", module: .clutter, title: "Slack downloads", status: .implemented, scan: .slackDownloads, detail: "Choose a folder containing exported Slack downloads, review individual files and move selected items to Recovery."),
        Feature(id: "clutter.photos", module: .clutter, title: "Photos library", status: .systemManaged, scan: nil, detail: "Use Photos duplicate management; do not modify a Photos library package."),
        Feature(id: "space.map", module: .space, title: "Interactive disk usage map", status: .implemented, scan: .space, detail: "Aggregate immediate folders, including package contents. Open tiles or rows to drill down; inspect logical and allocated sizes. Select individual files in the results to move them to Recovery."),
        Feature(id: "space.hidden", module: .space, title: "Hidden file review", status: .implemented, scan: .space, detail: "Hidden file and package-content review; symlinks and cloud placeholders are excluded."),
        Feature(id: "space.remove", module: .space, title: "Recoverable removal", status: .implemented, scan: .space, detail: "Select individual files from Space Map results and move them to Recovery. Open a folder to review its contents first."),
        Feature(id: "cloud.icloud", module: .cloud, title: "iCloud Drive local view", status: .implemented, scan: nil, detail: "Inspect locally present files without network calls. Remote-only items and sync state are unavailable offline."),
        Feature(id: "cloud.dropbox", module: .cloud, title: "Dropbox local view", status: .implemented, scan: nil, detail: "Inspect File Provider or legacy Dropbox folders locally. No account connection."),
        Feature(id: "cloud.gdrive", module: .cloud, title: "Google Drive local view", status: .implemented, scan: nil, detail: "Inspect File Provider folders locally. Remote account state is unavailable offline."),
        Feature(id: "cloud.onedrive", module: .cloud, title: "OneDrive local view", status: .implemented, scan: nil, detail: "Inspect File Provider folders locally. Remote account state is unavailable offline."),
        Feature(id: "cloud.remote", module: .cloud, title: "Cloud cleanup review", status: .partial, scan: nil, detail: "Inspect locally visible iCloud and File Provider files. Remote inventory, sync completion and provider deletion are unavailable offline."),
        Feature(id: "cloud.evict", module: .cloud, title: "Unsync local copies", status: .systemManaged, scan: nil, detail: "Use Finder Remove Download after verifying cloud sync."),
        Feature(id: "email.gmail", module: .email, title: "Local Mail index", status: .implemented, scan: nil, detail: "Read-only Apple Mail local index. No Gmail login, network request, message body or deletion."),
        Feature(id: "email.newsletters", module: .email, title: "Possible newsletters", status: .partial, scan: nil, detail: "Local sender and subject heuristic only; review manually. No unsubscribe action."),
        Feature(id: "email.unsubscribe", module: .email, title: "Unsubscribe suggestions", status: .partial, scan: nil, detail: "Filter local sender and subject hints such as newsletter and unsubscribe. The message body and List-Unsubscribe headers are not read; changes must be made in Mail."),
        Feature(id: "email.senders", module: .email, title: "Group by sender", status: .implemented, scan: nil, detail: "Read-only grouping from the local Apple Mail index."),
        Feature(id: "email.drafts", module: .email, title: "Draft review", status: .implemented, scan: nil, detail: "Local mailbox labels are shown; no draft deletion or sending."),
        Feature(id: "email.spam", module: .email, title: "Spam review", status: .implemented, scan: nil, detail: "Local mailbox labels and sender hints only; no provider spam training."),
        Feature(id: "email.archive", module: .email, title: "Archive and trash review", status: .implemented, scan: nil, detail: "Mailbox labels can be inspected locally. Mutations stay in Mail to preserve account semantics."),
        Feature(id: "email.preview", module: .email, title: "Message index preview", status: .implemented, scan: nil, detail: "Local headers and attachment counts only; message bodies are not read."),
        Feature(id: "email.smart", module: .email, title: "Smart email review", status: .partial, scan: nil, detail: "Local-only grouping and attachment hints; no model, account connection or mailbox mutation."),
        Feature(id: "tools.browser", module: .tools, title: "Browser tabs", status: .implemented, scan: nil, detail: "Bundled original Chrome extension lists tabs, duplicate URLs, discard and close with review."),
        Feature(id: "tools.browserusage", module: .tools, title: "Per-tab CPU and memory", status: .integrationRequired, scan: nil, detail: "Standard tabs API does not expose reliable per-tab resource metrics."),
        Feature(id: "tools.screen", module: .tools, title: "Screen cleaning", status: .partial, scan: nil, detail: "Fullscreen black panel; Escape exits. Keyboard and mouse remain active."),
        Feature(id: "tools.favorites", module: .tools, title: "Favorites", status: .implemented, scan: nil, detail: "Persist module favorites locally."),
        Feature(id: "assistant.commands", module: .assistant, title: "Local task assistant", status: .implemented, scan: nil, detail: "Deterministic command search routes to scanners and settings."),
        Feature(id: "assistant.eney", module: .assistant, title: "Local assistant search", status: .partial, scan: nil, detail: "Search PulseCare features by task name and description with no model or network connection. Free-form conversation and connected actions are not available."),
        Feature(id: "assistant.voice", module: .assistant, title: "On-device voice search", status: .partial, scan: nil, detail: "Use macOS speech recognition only when the current language supports offline operation. Audio stays on this Mac and fills local feature search; microphone and speech permission are requested only after you press the button."),
        Feature(id: "dashboard.cpu", module: .dashboard, title: "CPU utilization", status: .implemented, scan: nil, detail: "On-demand host CPU delta."),
        Feature(id: "dashboard.memory", module: .dashboard, title: "Memory pressure and usage", status: .implemented, scan: nil, detail: "On-demand host VM statistics; no purge."),
        Feature(id: "dashboard.disk", module: .dashboard, title: "Storage capacity", status: .implemented, scan: nil, detail: "Volume capacity API."),
        Feature(id: "dashboard.battery", module: .dashboard, title: "Battery health", status: .implemented, scan: nil, detail: "Read-only IOPowerSources summary."),
        Feature(id: "dashboard.process", module: .dashboard, title: "Resource-heavy processes", status: .implemented, scan: nil, detail: "On-demand ps snapshot."),
        Feature(id: "dashboard.background", module: .dashboard, title: "Low-resource background behavior", status: .implemented, scan: nil, detail: "No background worker, login item, automatic scan or timer. Default: quit on last window close. Optional idle menu bar mode."),
    ]
}
