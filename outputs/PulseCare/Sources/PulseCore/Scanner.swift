import Foundation
import CryptoKit
import ImageIO
import CoreGraphics
import Darwin
import CoreServices

public actor Scanner {
    public init() {}
    public func smartReview(root: URL) async throws -> ScanReport {
        let cleanup = try await ScanProgress.stage("Checking caches and logs", step: 1, of: 3, span: 0...0.95) { try await self.scan(.cleanup, root: root, limits: .complete) }
        let security = try await ScanProgress.stage("Checking apps and startup programs", step: 2, of: 3, span: 0.95...0.99) { try await self.scan(.securityReview, root: root) }
        let reviewed = Set(security.findings.map(\.path))
        let startup = try await ScanProgress.stage("Checking startup items", step: 3, of: 3, span: 0.99...1) { try await self.scan(.startup, root: root) }.removingFindings(withIDs: reviewed)
        return ScanReport(
            kind: .cleanup, root: cleanup.root,
            findings: cleanup.findings.filter { !reviewed.contains($0.path) } + security.findings + startup.findings,
            examined: cleanup.examined + security.examined + startup.examined,
            skipped: cleanup.skipped + security.skipped + startup.skipped,
            elapsed: cleanup.elapsed + security.elapsed + startup.elapsed,
            partial: cleanup.partial || startup.partial,
            warnings: cleanup.warnings + security.warnings + startup.warnings,
            totalLogicalBytes: cleanup.totalLogicalBytes + startup.totalLogicalBytes,
            totalAllocatedBytes: cleanup.totalAllocatedBytes + startup.totalAllocatedBytes
        )
    }

    public func scan(_ kind: ScanKind, root: URL, limits: ScanLimits = ScanLimits(), targetCategories: Set<String>? = nil) async throws -> ScanReport {
        if kind == .trash { return try await trashInventory(home: root, limits: limits) }
        if kind == .externalTrash { return try await externalTrashInventory(limits: limits) }
        if kind == .securityReview { return try await securityReview(home: root) }
        if kind == .devCaches { return try DevCaches.scan(home: root, limits: limits) }
        if kind == .projects { return try ProjectFolders.scan(root: root, limits: limits) }
        if kind == .documentVersions { return try await documentVersions(root: root) }
        if kind == .appLeftovers { return try await applicationLeftovers(applications: root, home: FileManager.default.homeDirectoryForCurrentUser, limits: limits) }
        if kind == .appResources { return try await applicationResources(app: root, home: FileManager.default.homeDirectoryForCurrentUser, limits: limits) }
        try Task.checkCancellation()
        let root = URL(fileURLWithPath: try canonicalPath(root.path))
        guard try FileSnapshot.capture(root).directory else { throw CareError.unsafePath }
        let started = Date(), fm = FileManager.default
        var findings: [Finding] = [], warnings: [String] = [], files: [FileSnapshot] = []
        var examined = 0, skipped = 0, logical: Int64 = 0, allocated: Int64 = 0, partial = false
        var seen = Set<String>()
        var spaceStats: [String: (logical: Int64, allocated: Int64)] = [:]
        func warn(_ message: String) { if warnings.count < 20 { warnings.append(message) } }
        func add(_ snapshot: FileSnapshot, _ category: String, _ reason: String, recoverable: Bool = true, group: String? = nil, keptCopy: FileSnapshot? = nil) {
            var info = stat()
            // SF_RESTRICTED (0x00080000) marks files protected by System Integrity Protection.
            let locked = lstat(snapshot.path, &info) == 0 && info.st_flags & (UInt32(UF_IMMUTABLE) | UInt32(SF_IMMUTABLE) | 0x0008_0000) != 0
            var note = locked ? "Locked or protected by macOS. " + reason : reason, movable = recoverable && !locked
            if category == "User caches", let kept = KeptCaches.reason(snapshot.path) { note = kept; movable = false }
            if movable && ["/Library/Mobile Documents/", "/Library/CloudStorage/"].contains(where: snapshot.path.contains) {
                note = "In cloud storage, so removing it also removes it from your other devices. " + note
            }
            findings.append(Finding(snapshot: snapshot, category: category, reason: note, recoverable: movable, group: group, keptCopy: keptCopy))
        }
        let targets = Self.targets(kind, root: root).filter { targetCategories?.contains($0.1) ?? true }
        var sources: [(target: URL, category: String, path: String, enumerator: FileManager.DirectoryEnumerator)] = []
        for (target, category) in targets {
            guard fm.fileExists(atPath: target.path) else { continue }
            let targetPath = try canonicalPath(target.path)
            guard targetPath == target.path else {
                skipped += 1; warn("Excluded a redirected scan target: \(target.path)"); continue
            }
            guard targetPath == root.path || RecoveryStore.contains(targetPath, root: root.path) else {
                skipped += 1; warn("Excluded a target outside the selected root: \(target.path)"); continue
            }
            guard let enumerator = fm.enumerator(at: target, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isPackageKey, .isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .fileAllocatedSizeKey, .contentAccessDateKey], options: [.space, .languages, .universalBinaries, .legacyBinaries].contains(kind) ? [] : [.skipsPackageDescendants], errorHandler: { url, error in
                skipped += 1; warn("\(url.path): \(error.localizedDescription)"); return true
            }) else { skipped += 1; warn("Cannot enumerate \(target.path)"); continue }
            sources.append((target, category, targetPath, enumerator))
        }
        let measuresFolders = [.backups, .xcodeArchives, .xcodeDeviceSupport, .applications, .applicationUsage, .simulatorDevices].contains(kind)
        let steps = measuresFolders || kind == .duplicates || kind == .similarImages ? 2 : 1
        ScanProgress.send("Checking files", of: steps, done: 0)
        // Folders take turns, so one large folder cannot use up the whole budget before the others are read.
        scanning: while !sources.isEmpty {
            let source = sources.removeFirst()
            let (target, category, targetPath, enumerator) = source
            var turn = 0, finished = false
            while turn < 512 {
                guard let url = autoreleasepool(invoking: { enumerator.nextObject() as? URL }) else { finished = true; break }
                try Task.checkCancellation()
                if examined >= limits.maxFiles || Date().timeIntervalSince(started) >= limits.maxSeconds { partial = true; break scanning }
                turn += 1
                examined += 1
                if examined % 512 == 0 { ScanProgress.send("Checking files", of: steps, done: examined); await Task.yield() }
                try autoreleasepool {
                    do {
                        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isPackageKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .contentAccessDateKey])
                        if values.isSymbolicLink == true { enumerator.skipDescendants(); skipped += 1; return }
                        if url.path.contains("/PulseCare/Recovery") || [".git", ".build", "node_modules", ".Trash"].contains(url.lastPathComponent) && kind != .trash {
                            enumerator.skipDescendants(); skipped += 1; return
                        }
                        let s = try FileSnapshot.capture(url)
                        guard RecoveryStore.contains(s.path, root: targetPath) else { skipped += 1; return }
                        if !seen.insert("\(s.device):\(s.inode)").inserted { skipped += 1; return }
                        if kind == .appIntegrity, url.pathExtension == "app", s.directory {
                            enumerator.skipDescendants()
                            let result = AppCodeIntegrity.check(url)
                            let status = result == errSecSuccess ? "Signature valid" : result == errSecCSUnsigned ? "No code signature" : "Signature check failed"
                            add(s, status, "Static code-signature check across all architectures. A failed check can reflect unsigned or modified packaging; it is not evidence of malware. Status code: \(result). Reveal in Finder.", recoverable: false)
                            return
                        }
                        if [.applications, .applicationUsage].contains(kind), url.pathExtension == "app", s.directory {
                            enumerator.skipDescendants()
                            let info: [String: Any]
                            do {
                                info = try Self.readPlist(url.appendingPathComponent("Contents/Info.plist"))
                            } catch {
                                skipped += 1
                                if warnings.count < 20 { warnings.append("Skipped app with unreadable or malformed Info.plist: \(url.lastPathComponent)") }
                                return
                            }
                            let id = (info["CFBundleIdentifier"] as? String).flatMap { $0.count <= 255 ? $0 : nil } ?? "Unknown bundle ID"
                            let version = (info["CFBundleShortVersionString"] as? String).flatMap { $0.count <= 128 ? $0 : nil } ?? "Unknown version"
                            if kind == .applicationUsage {
                                let metadata = MDItemCreate(kCFAllocatorDefault, url.path as CFString)
                                let lastUse = metadata.flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
                                let category = lastUse.map { Date().timeIntervalSince($0) > 180 * 86400 ? "Last observed use over 180 days ago" : "Recently used" } ?? "Usage metadata unavailable"
                                add(s, category, "\(id) • \(version). Last observed use: \(lastUse?.formatted() ?? "Unknown"). Spotlight metadata can be incomplete.", recoverable: false)
                            } else {
                                add(s, "Application", "\(id) • \(version). Related files require a separate explicit folder scan.", recoverable: id != "Unknown bundle ID" && !id.hasPrefix("com.apple."))
                            }
                            return
                        }
                        if kind == .plugins, s.directory, ["component", "vst", "vst3", "aaxplugin", "bundle"].contains(url.pathExtension.lowercased()) {
                            enumerator.skipDescendants()
                            let metadata = (try? Self.bundleMetadata(url)) ?? "Malformed or unreadable bundle metadata"
                            add(s, "Audio plugin", metadata + ". Review in the owning audio application.", recoverable: false)
                            return
                        }
                        if kind == .backups, s.directory, url.deletingLastPathComponent().path == target.path {
                            enumerator.skipDescendants()
                            let metadata = (try? Self.backupMetadata(url)) ?? "Malformed or unreadable backup metadata. Review this backup folder."
                            add(s, "Device backup", metadata, recoverable: RecoveryStore.hasDeviceBackupMetadata(url))
                            return
                        }
                        if kind == .languages, s.directory, url.pathExtension == "lproj" {
                            enumerator.skipDescendants()
                            add(s, "Language resource", "Localized resource directory. Review in Finder.", recoverable: false)
                            return
                        }
                        if s.directory && [.xcodeArchives, .simulatorDevices, .xcodeDeviceSupport].contains(kind) {
                            let immediate = url.deletingLastPathComponent().path == target.path
                            switch kind {
                            case .xcodeArchives where url.pathExtension.lowercased() == "xcarchive":
                                enumerator.skipDescendants()
                                add(s, category, "Archive bundle. Keep archives you may need for distribution or crash symbolication.")
                            case .simulatorDevices, .xcodeDeviceSupport:
                                enumerator.skipDescendants()
                                guard immediate else { return }
                                if kind == .simulatorDevices {
                                    guard UUID(uuidString: url.lastPathComponent) != nil,
                                          let device = try? Self.readPlist(url.appendingPathComponent("device.plist")) else { return }
                                    let name = device["name"] as? String ?? "Unnamed simulator"
                                    let runtime = device["runtime"] as? String ?? "Runtime unavailable"
                                    add(s, category, "\(name) • \(runtime). Deleting it also deletes the apps and data inside this simulator.", recoverable: false)
                                } else {
                                    add(s, category, "Device support folder. Quit Xcode before moving it.")
                                }
                            default: break
                            }
                            return
                        }
                        if kind == .deepCaches, category == "Sandboxed app cache" {
                            let components = url.path.dropFirst(target.path.count).split(separator: "/")
                            let cachePath: [Substring] = ["Data", "Library", "Caches"]
                            let depth = min(max(components.count - 1, 0), cachePath.count)
                            guard !components.isEmpty,
                                  components.dropFirst().prefix(depth).elementsEqual(cachePath.prefix(depth)),
                                  components.count > 4 || s.directory else {
                                enumerator.skipDescendants()
                                return
                            }
                        }
                        if kind == .deepCaches, category.hasSuffix("profile cache") {
                            let components = url.path.dropFirst(target.path.count).split(separator: "/")
                            guard let profile = components.first,
                                  profile == "Default" || (profile.hasPrefix("Profile ") && Int(profile.dropFirst(8)) != nil) else {
                                enumerator.skipDescendants()
                                return
                            }
                            if components.count >= 2, !["Cache", "Code Cache", "GPUCache"].contains(String(components[1])) {
                                enumerator.skipDescendants()
                                return
                            }
                            guard components.count >= 3 || s.directory else { return }
                        }
                        if s.directory {
                            if values.isPackage == true && kind != .space { skipped += 1 }
                            if kind == .startup || kind == .sharedLaunchJobs { enumerator.skipDescendants() }
                            return
                        }
                        let cloudOnly = values.isUbiquitousItem == true && values.ubiquitousItemDownloadingStatus != .current
                        if cloudOnly || s.dataless { skipped += 1; return }
                        logical += s.bytes; allocated += s.allocated
                        switch kind {
                        case .documentVersions, .securityReview: break
                        case .applicationUsage: break
                        case .systemCaches:
                            add(s, "Shared application cache", "Readable cache entry. Review its path and owning application.", recoverable: false)
                        case .languages: break
                        case .universalBinaries, .legacyBinaries:
                            let handle = try Self.openVerified(s)
                            defer { try? handle.close() }
                            let data = try handle.read(upToCount: 4096) ?? Data()
                            try Self.verify(handle, s)
                            let architectures = BinaryArchitectures.read(data)
                            let matches = kind == .universalBinaries
                                ? architectures.count > 1
                                : !architectures.isEmpty && architectures.allSatisfy { !$0.is64Bit }
                            if matches {
                                add(s, kind == .universalBinaries ? "Universal executable" : "32-bit executable",
                                    architectures.map(\.name).joined(separator: ", ") + ". Review in Finder.", recoverable: false)
                            }
                        case .duplicates: if s.bytes > 0 { files.append(s) }
                        case .similarImages:
                            if ["jpg", "jpeg", "png", "heic", "tiff", "webp"].contains(url.pathExtension.lowercased()), s.bytes <= 50 * 1024 * 1024 { files.append(s) }
                        case .cleanup:
                            guard Date().timeIntervalSince1970 - Double(s.modifiedSeconds) >= 7 * 86400 else { break }
                            if Self.aiToolCategories.contains(category) {
                                add(s, category, "AI tool folder. It can hold downloaded models, chats and sign-in tokens, so it is listed for review only.", recoverable: false)
                            } else {
                                add(s, category, "Generated file older than seven days. Quit the owning application before removal; age alone does not prove it is unused.")
                            }
                        case .largeFiles: if s.bytes >= limits.largeBytes { add(s, "Large files", "Size exceeds the review threshold. Personal file; no automatic selection.") }
                        case .oldFiles:
                            if let accessed = values.contentAccessDate, Date().timeIntervalSince(accessed) > 180 * 86400 {
                                add(s, "Old files", "Access date exceeds 180 days. Access timestamps may be unreliable.")
                            }
                        case .space:
                            let relative = s.path.dropFirst(root.path == "/" ? 1 : root.path.count + 1)
                            if let child = relative.split(separator: "/").first {
                                let path = root.appendingPathComponent(String(child)).path
                                let old = spaceStats[path] ?? (0, 0)
                                spaceStats[path] = (old.logical + s.bytes, old.allocated + s.allocated)
                            }
                        case .installers:
                            if ["dmg", "pkg", "iso", "zip"].contains(url.pathExtension.lowercased()) { add(s, "Installers", "Downloaded installer or archive. Review contents before removal.") }
                        case .preferences:
                            guard url.pathExtension.lowercased() == "plist" else { return }
                            let byteLimit = 1_048_576
                            guard s.bytes <= Int64(byteLimit) else {
                                skipped += 1
                                warn("Skipped a preference file larger than 1 MiB.")
                                return
                            }
                            let handle = try Self.openVerified(s)
                            defer { try? handle.close() }
                            let data = try handle.read(upToCount: byteLimit + 1) ?? Data()
                            try Self.verify(handle, s)
                            guard data.count == s.bytes else { throw CareError.changed }
                            do {
                                _ = try PropertyListSerialization.propertyList(from: data, format: nil)
                            } catch {
                                add(s, "Malformed preference file", "Could not parse this file as a property list. Review it before attempting any repair.", recoverable: false)
                            }
                        case .firmware:
                            if url.pathExtension.lowercased() == "ipsw" {
                                add(s, category, "Downloaded device firmware. Select to move it to Trash or reveal it in Finder.")
                            }
                        case .xcodeArchives, .simulatorDevices, .xcodeDeviceSupport: break
                        case .startup, .sharedLaunchJobs:
                            guard url.pathExtension == "plist" else { return }
                            guard s.bytes <= 1_048_576 else { skipped += 1; return }
                            let handle = try Self.openVerified(s); defer { try? handle.close() }
                            let data = try handle.read(upToCount: 1_048_576) ?? Data(); try Self.verify(handle, s)
                            guard data.count <= 1_048_576, let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { skipped += 1; return }
                            let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first
                            let label = plist["Label"] as? String ?? url.lastPathComponent
                            let missing = program?.hasPrefix("/") == true && !fm.fileExists(atPath: program!)
                            add(s, missing ? "Broken startup entry" : "Startup entry", "\(label) • \(program ?? "Executable not declared"). \(missing ? "Declared executable is missing." : "Manage enable/disable through System Settings.")", recoverable: false)
                        case .periodicJobs:
                            guard url.pathExtension.lowercased() == "plist", s.bytes <= 1_048_576 else { return }
                            let handle = try Self.openVerified(s); defer { try? handle.close() }
                            let data = try handle.read(upToCount: 1_048_577) ?? Data(); try Self.verify(handle, s)
                            guard data.count == s.bytes, let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { skipped += 1; return }
                            guard let schedule = Self.launchdScheduleDescription(plist) else { return }
                            let label = plist["Label"] as? String ?? url.deletingPathExtension().lastPathComponent
                            add(s, "Scheduled launchd job", "\(label) • \(schedule). Inventory only; launchd controls execution.", recoverable: false)
                        case .deepCaches: add(s, category, "Quit the owning app before moving this cache file to Trash.")
                        case .privacy: add(s, category, "Browser data inventory. Use the browser's Clear Browsing Data controls; live databases are never edited.", recoverable: false)
                        case .cloud: add(s, category, "Stored on this Mac. Remove Download checks that the cloud has it, then frees the local copy.", recoverable: false)
                        case .aiModels:
                            let format = url.pathExtension.lowercased()
                            let known = ["gguf", "safetensors", "bin", "json"].contains(format) || url.lastPathComponent.hasPrefix("sha256-")
                            if known { add(s, "Local model " + (format.isEmpty ? "blob" : format), "\(category). \(displayBytes(s.bytes)). Model files may be referenced by several local models.", recoverable: false) }
                        case .chatAttachments:
                            let ext = url.pathExtension.lowercased()
                            let type: String
                            switch ext {
                            case "jpg", "jpeg", "png", "heic", "gif", "webp", "tiff": type = "Photo"
                            case "mp4", "mov", "m4v", "mkv", "webm": type = "Video"
                            case "opus", "ogg", "m4a", "mp3", "aac", "wav", "caf": type = "Audio"
                            default: type = "Document or other"
                            }
                            add(s, category + " • " + type, "Local attachment metadata • \(displayBytes(s.bytes)). May be the only local copy. Quit the owning app before moving this file to Trash.")
                        case .mailAttachments:
                            add(s, "Mail download: " + (url.pathExtension.isEmpty ? "other" : url.pathExtension.lowercased()), "Downloaded attachment • \(displayBytes(s.bytes)) • modified \(Date(timeIntervalSince1970: Double(s.modifiedSeconds)).formatted()). Quit Mail before moving to Trash.")
                        case .systemLogs, .deletedUsers, .backups, .trash, .plugins:
                            add(s, category, "Inventory for manual review; this may be the only copy. Reveal in Finder.", recoverable: false)
                        case .downloads, .slackDownloads: add(s, "Downloads", "Personal download. Review before recovery-folder move.")
                        case .security: break
                        case .externalTrash: break
                        case .applications, .appResources, .appLeftovers, .appIntegrity, .devCaches, .projects: break
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { skipped += 1; warn("\(url.path): \(error.localizedDescription)") }
                }
            }
            if !finished { sources.append(source) }
        }
        if kind == .space {
            for (path, size) in spaceStats.sorted(by: { $0.value.logical > $1.value.logical }).prefix(limits.maxResults) {
                if let snapshot = try? FileSnapshot.capture(URL(fileURLWithPath: path)) {
                    findings.append(Finding(snapshot: snapshot, category: "Disk usage", reason: "\(displayBytes(size.logical)) logical • \(displayBytes(size.allocated)) allocated. Cloud placeholders and symlinks are excluded.", recoverable: !snapshot.directory && !snapshot.dataless, measuredBytes: size.logical, measuredAllocated: size.allocated))
                }
            }
            if spaceStats.count > limits.maxResults { partial = true }
        }
        if kind == .duplicates {
            let sizeGroups = Dictionary(grouping: files, by: \.bytes).values.filter { $0.count > 1 }.sorted { $0[0].bytes > $1[0].bytes }
            var counted = Set<String>(), compared = 0
            let toCompare = sizeGroups.reduce(0) { $0 + $1.count }
            comparing: for candidates in sizeGroups {
                var hashes: [String: [FileSnapshot]] = [:]
                for s in Self.originalsFirst(candidates) {
                    try Task.checkCancellation()
                    ScanProgress.send("Comparing files", step: 2, of: steps, done: compared, total: toCompare); compared += 1
                    if Date().timeIntervalSince(started) >= limits.maxSeconds { partial = true; break comparing }
                    do {
                        let hash = try Self.digest(s, deadline: started.addingTimeInterval(limits.maxSeconds))
                        if let original = hashes[hash]?.first, try Self.equal(original, s, deadline: started.addingTimeInterval(limits.maxSeconds)) {
                            add(s, "Exact duplicate", "Identical content, checked byte by byte. Keeps: \(original.path)", group: hash, keptCopy: original)
                            if let id = SharedBlocks.identifier(original.path) { counted.insert(id) }
                            if let id = SharedBlocks.identifier(s.path), !counted.insert(id).inserted, let last = findings.popLast() {
                                findings.append(Finding(snapshot: last.snapshot, category: last.category,
                                                        reason: "This copy shares its disk space with another, so removing it frees almost nothing. " + last.reason,
                                                        recoverable: last.recoverable, group: last.group, measuredBytes: 0, measuredAllocated: 0, keptCopy: last.keptCopy))
                            }
                        } else { hashes[hash, default: []].append(s) }
                    } catch is CancellationError { throw CancellationError() }
                    catch { skipped += 1; if Date().timeIntervalSince(started) >= limits.maxSeconds { partial = true }; warn(error.localizedDescription) }
                }
            }
        }
        if kind == .similarImages {
            var hashes: [(FileSnapshot, UInt64)] = []
            for (index, s) in Self.originalsFirst(files).prefix(1000).enumerated() {
                try Task.checkCancellation()
                ScanProgress.send("Comparing pictures", step: 2, of: steps, done: index, total: min(1000, files.count))
                if Date().timeIntervalSince(started) >= limits.maxSeconds { partial = true; break }
                if let hash = Self.imageHash(s) {
                    if let match = hashes.first(where: { ($0.1 ^ hash).nonzeroBitCount <= 5 }) {
                        add(s, "Similar image", "Perceptual similarity suggestion; compare visually with \(match.0.path).", group: match.0.path, keptCopy: match.0)
                    } else { hashes.append((s, hash)) }
                } else { skipped += 1 }
            }
            if files.count > 1000 { partial = true; warn("Similar-image analysis is limited to 1,000 images per scan.") }
        }
        if measuresFolders {
            let deadline = started.addingTimeInterval(limits.maxSeconds)
            for index in findings.indices where findings[index].snapshot.directory {
                ScanProgress.send("Measuring sizes", step: 2, of: steps, done: index, total: findings.count)
                findings[index] = try Self.measured(findings[index], deadline: deadline)
            }
            if findings.contains(where: { $0.snapshot.directory && $0.measuredBytes == nil }) { warn("Some folders could not be fully read, so their size is not shown.") }
        }
        let matches = findings.count
        if matches > limits.maxResults {
            findings = Self.largest(findings, limit: limits.maxResults); partial = true
            warnings.insert("Showing the largest \(findings.count) of \(matches) results, with room kept for every category. Scan again after cleaning to see the rest.", at: 0)
        }
        if kind == .security { warn("No malware engine is configured. No security verdict is available. Use macOS security controls or install an independently licensed engine.") }
        if partial { warn("A time, file, image or result budget was reached. Results are partial; choose a narrower folder.") }
        if skipped > 0 { warn("Some entries were excluded or unreadable. Excluded packages, cloud placeholders and symlinks are not evidence of empty storage.") }
        return ScanReport(kind: kind, root: root.path, findings: findings.sorted { $0.bytes > $1.bytes }, examined: examined, skipped: skipped, elapsed: Date().timeIntervalSince(started), partial: partial, warnings: warnings, totalLogicalBytes: logical, totalAllocatedBytes: allocated)
    }

    /// The first of several matching files is the one that stays, so names like "file (1)", "file copy" and "file 2" go last.
    static func originalsFirst(_ files: [FileSnapshot]) -> [FileSnapshot] {
        func parts(_ file: FileSnapshot) -> (stem: String, ext: String) {
            let url = URL(fileURLWithPath: file.path.lowercased())
            return (url.deletingPathExtension().lastPathComponent, url.pathExtension)
        }
        let names = Set(files.map { let part = parts($0); return part.stem + "." + part.ext })
        let ranked = files.map { file -> (file: FileSnapshot, copy: Bool) in
            let (stem, ext) = parts(file)
            if stem.range(of: #"( ?\(\d+\)| copy( \d+)?)$"#, options: .regularExpression) != nil { return (file, true) }
            // A plain number is only a copy mark when the unnumbered file is here too.
            guard let number = stem.range(of: #" \d+$"#, options: .regularExpression) else { return (file, false) }
            return (file, names.contains(stem[..<number.lowerBound] + "." + ext))
        }
        return ranked.sorted { $0.copy == $1.copy ? $0.file.path < $1.file.path : !$0.copy }.map(\.file)
    }

    /// Keeps an equal share of the largest results in each category, then fills what is left with the largest overall.
    static func largest(_ findings: [Finding], limit: Int) -> [Finding] {
        let groups = Dictionary(grouping: findings.sorted { $0.bytes > $1.bytes }, by: \.category).values
        let share = limit / max(1, groups.count)
        let rest = groups.flatMap { $0.dropFirst(share) }.sorted { $0.bytes > $1.bytes }
        let kept = groups.flatMap { $0.prefix(share) }
        return kept + rest.prefix(limit - kept.count)
    }

    /// Adds the size of a folder's contents. Leaves it unknown if the folder cannot be read completely in time.
    static func measured(_ finding: Finding, deadline: Date) throws -> Finding {
        guard let size = try folderSize(finding.path, deadline: deadline) else { return finding }
        return Finding(snapshot: finding.snapshot, category: finding.category, reason: finding.reason, recoverable: finding.recoverable,
                       group: finding.group, measuredBytes: size.logical, measuredAllocated: size.allocated, keptCopy: finding.keptCopy)
    }
    private static func folderSize(_ path: String, deadline: Date) throws -> (logical: Int64, allocated: Int64)? {
        guard let name = strdup(path) else { return nil }
        defer { free(name) }
        var paths: [UnsafeMutablePointer<CChar>?] = [name, nil]
        // Physical walk: links are never followed and other volumes are not entered.
        guard let tree = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return nil }
        defer { fts_close(tree) }
        var logical: Int64 = 0, allocated: Int64 = 0, entries = 0, hardLinks = Set<UInt64>(), shared = Set<String>()
        while let entry = fts_read(tree) {
            entries += 1
            if entries % 512 == 0 { try Task.checkCancellation(); guard Date() < deadline else { return nil } }
            switch Int32(entry.pointee.fts_info) {
            case FTS_F:
                let info = entry.pointee.fts_statp.pointee
                if info.st_nlink > 1, !hardLinks.insert(info.st_ino).inserted { continue }
                if info.st_size > 0, let id = SharedBlocks.identifier(String(cString: entry.pointee.fts_path)), !shared.insert(id).inserted { continue }
                logical += Int64(info.st_size); allocated += Int64(info.st_blocks) * 512
            case FTS_DNR, FTS_ERR, FTS_NS: return nil
            default: continue
            }
        }
        return (logical, allocated)
    }

    public func applicationResources(app: URL, home: URL, limits: ScanLimits = ScanLimits(), includeBundle: Bool = false) async throws -> ScanReport {
        try Task.checkCancellation()
        let started = Date(), home = URL(fileURLWithPath: try canonicalPath(home.path))
        guard app.pathExtension == "app" else { throw CareError.unsafePath }
        let info = try FileSnapshot.capture(app.appendingPathComponent("Contents/Info.plist"))
        guard info.bytes <= 65_536 else { throw CareError.unsafePath }
        let handle = try Self.openVerified(info); defer { try? handle.close() }
        let data = try handle.read(upToCount: 65_536) ?? Data(); try Self.verify(handle, info)
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = plist["CFBundleIdentifier"] as? String, id.count <= 255,
              id.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+$"#, options: .regularExpression) != nil else { throw CareError.unsafePath }
        let candidates = ["Library/Preferences/\(id).plist", "Library/Caches/\(id)", "Library/Logs/\(id)", "Library/Application Support/\(id)", "Library/Containers/\(id)", "Library/Saved Application State/\(id).savedState", "Library/HTTPStorages/\(id)", "Library/WebKit/\(id)", "Library/Application Scripts/\(id)", "Library/Cookies/\(id).binarycookies"]
        var findings: [Finding] = [], examined = 0, skipped = 0, partial = false, warnings: [String] = []
        var logical: Int64 = 0, allocated: Int64 = 0
        let twin = Self.otherCopy(of: id, besides: app, in: [app.deletingLastPathComponent(), home.appendingPathComponent("Applications"), URL(fileURLWithPath: "/Applications")])
        for candidate in candidates {
            try Task.checkCancellation()
            guard examined < limits.maxFiles, findings.count < limits.maxResults, Date().timeIntervalSince(started) < limits.maxSeconds else { partial = true; break }
            let url = home.appendingPathComponent(candidate)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                let snapshot = try FileSnapshot.capture(url)
                guard RecoveryStore.contains(snapshot.path, root: home.path) else { throw CareError.outOfScope }
                if snapshot.directory {
                    let remaining = ScanLimits(maxFiles: limits.maxFiles - examined, maxResults: limits.maxResults - findings.count, maxSeconds: limits.maxSeconds - Date().timeIntervalSince(started))
                    let report = try await scan(.downloads, root: url, limits: remaining)
                    findings += report.findings.map { Finding(snapshot: $0.snapshot, category: "Application resources", reason: "Exact bundle identifier \(id). This may include personal application data. Quit the application before removal.", recoverable: !id.hasPrefix("com.apple.")) }
                    examined += report.examined; skipped += report.skipped; logical += report.totalLogicalBytes; allocated += report.totalAllocatedBytes
                    partial = partial || report.partial; warnings += report.warnings.prefix(max(0, 20 - warnings.count))
                } else {
                    findings.append(Finding(snapshot: snapshot, category: "Application preference", reason: "Exact bundle identifier \(id). Preference reset removes customization.", recoverable: !id.hasPrefix("com.apple.")))
                    examined += 1; logical += snapshot.bytes; allocated += snapshot.allocated
                }
            } catch is CancellationError { throw CancellationError() }
            catch { skipped += 1; if warnings.count < 20 { warnings.append(error.localizedDescription) } }
        }
        if let twin {
            findings = findings.map { Finding(snapshot: $0.snapshot, category: $0.category, reason: "Also used by \(twin), another installed copy of this app.", recoverable: false) }
        }
        if includeBundle {
            let bundle = try FileSnapshot.capture(app)
            guard bundle.directory, !bundle.dataless else { throw CareError.unsafePath }
            findings.append(try Self.measured(Finding(snapshot: bundle, category: "Application bundle",
                                                      reason: id, recoverable: !id.hasPrefix("com.apple.")), deadline: started.addingTimeInterval(limits.maxSeconds)))
        }
        warnings.append("Only exact bundle-ID paths are associated. Shared containers, vendor-named folders, external data and system-wide resources are not included.")
        return ScanReport(kind: .appResources, root: home.path, findings: findings.sorted { $0.bytes > $1.bytes }, examined: examined, skipped: skipped, elapsed: Date().timeIntervalSince(started), partial: partial, warnings: warnings, totalLogicalBytes: logical, totalAllocatedBytes: allocated)
    }

    private static func otherCopy(of id: String, besides app: URL, in folders: [URL]) -> String? {
        let chosen = try? canonicalPath(app.path)
        for folder in folders {
            for other in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where other.pathExtension == "app" {
                guard (try? canonicalPath(other.path)) != chosen,
                      (try? readPlist(other.appendingPathComponent("Contents/Info.plist")))?["CFBundleIdentifier"] as? String == id else { continue }
                return other.path
            }
        }
        return nil
    }

    public func applicationLeftovers(applications: URL, home: URL, limits: ScanLimits = ScanLimits()) async throws -> ScanReport {
        try Task.checkCancellation()
        let started = Date()
        let applications = URL(fileURLWithPath: try canonicalPath(applications.path))
        let home = URL(fileURLWithPath: try canonicalPath(home.path))
        guard try FileSnapshot.capture(applications).directory, try FileSnapshot.capture(home).directory else { throw CareError.unsafePath }
        let fm = FileManager.default
        var installed = Set<String>(), warnings: [String] = [], examined = 0, skipped = 0, installedScanPartial = false
        func warn(_ value: String) { if warnings.count < 20 { warnings.append(value) } }
        let appEnumerator = fm.enumerator(at: applications, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey], options: [.skipsHiddenFiles], errorHandler: { url, error in
            skipped += 1; warn("Application folder access issue: \(url.lastPathComponent) (\(error.localizedDescription))"); return true
        })
        if let appEnumerator {
            while let url = appEnumerator.nextObject() as? URL {
                try Task.checkCancellation()
                if examined >= limits.maxFiles || Date().timeIntervalSince(started) >= limits.maxSeconds { installedScanPartial = true; break }
                examined += 1
                let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                if values?.isSymbolicLink == true { appEnumerator.skipDescendants(); skipped += 1; continue }
                guard url.pathExtension == "app", values?.isDirectory == true else { continue }
                appEnumerator.skipDescendants()
                do {
                    let info = try Self.readPlist(url.appendingPathComponent("Contents/Info.plist"))
                    if let id = info["CFBundleIdentifier"] as? String, Self.validBundleIdentifier(id) { installed.insert(id) }
                } catch { skipped += 1; warn("Could not identify an installed app bundle: \(url.lastPathComponent)") }
            }
        } else { skipped += 1; warn("Could not enumerate the Applications folder.") }

        if installedScanPartial {
            warn("The installed-app inventory reached its scan limit. No leftover candidates were reported because the installed-app list may be incomplete.")
            return ScanReport(kind: .appLeftovers, root: home.path, findings: [], examined: examined, skipped: skipped, elapsed: Date().timeIntervalSince(started), partial: true, warnings: warnings, totalLogicalBytes: 0, totalAllocatedBytes: 0)
        }

        var findings: [Finding] = []
        let roots = ["Library/Preferences", "Library/Caches", "Library/Logs", "Library/Application Support", "Library/Containers", "Library/Saved Application State"]
        for relative in roots {
            try Task.checkCancellation()
            guard examined < limits.maxFiles, findings.count < limits.maxResults, Date().timeIntervalSince(started) < limits.maxSeconds else { break }
            let root = home.appendingPathComponent(relative)
            guard fm.fileExists(atPath: root.path) else { continue }
            let resolved: String
            do { resolved = try canonicalPath(root.path) } catch { skipped += 1; continue }
            guard resolved == root.path else { skipped += 1; warn("Skipped redirected support root: \(relative)"); continue }
            let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, error in
                skipped += 1; warn("Support folder access issue: \(url.lastPathComponent) (\(error.localizedDescription))"); return true
            })
            guard let enumerator else { skipped += 1; continue }
            while let url = enumerator.nextObject() as? URL {
                try Task.checkCancellation()
                if examined >= limits.maxFiles || findings.count >= limits.maxResults || Date().timeIntervalSince(started) >= limits.maxSeconds { break }
                examined += 1
                if examined % 256 == 0 { await Task.yield() }
                do {
                    let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                    if values.isSymbolicLink == true { enumerator.skipDescendants(); skipped += 1; continue }
                    var name = url.lastPathComponent
                    for suffix in [".savedState", ".plist"] where name.hasSuffix(suffix) { name.removeLast(suffix.count) }
                    guard Self.validBundleIdentifier(name), !installed.contains(name) else { continue }
                    let snapshot = try FileSnapshot.capture(url)
                    guard RecoveryStore.contains(snapshot.path, root: resolved) else { skipped += 1; continue }
                    if values.isDirectory == true { enumerator.skipDescendants() }
                    findings.append(Finding(snapshot: snapshot, category: "Possible app leftover", reason: "Exact bundle identifier \(name); no matching app bundle was found in the scanned Applications folder. Ownership and continued use are unverified. Read-only review only.", recoverable: false))
                } catch { skipped += 1; warn("Skipped unreadable support item: \(url.lastPathComponent)") }
            }
        }
        let partial = examined >= limits.maxFiles || findings.count >= limits.maxResults || Date().timeIntervalSince(started) >= limits.maxSeconds
        if partial { warn("Application leftover review reached a file, result or time limit. Results are partial.") }
        warn("Only exact reverse-DNS bundle-ID matches are listed. Vendor-name matches, shared folders, databases and external support paths are excluded. Candidates are never selectable for removal.")
        return ScanReport(kind: .appLeftovers, root: home.path, findings: findings.sorted { $0.path < $1.path }, examined: examined, skipped: skipped, elapsed: Date().timeIntervalSince(started), partial: partial, warnings: warnings, totalLogicalBytes: 0, totalAllocatedBytes: 0)
    }

    public func externalTrashInventory(limits: ScanLimits = ScanLimits(), mountedVolumes overrideVolumes: [URL]? = nil, userID overrideUserID: String? = nil) async throws -> ScanReport {
        try Task.checkCancellation()
        let started = Date()
        let volumes: [URL]
        if let overrideVolumes { volumes = overrideVolumes }
        else {
            let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsInternalKey], options: [.skipHiddenVolumes]) ?? []
            volumes = mounted.filter { (try? $0.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal) == false }
        }
        let roots = Self.externalTrashRoots(volumes: volumes, userID: overrideUserID ?? String(getuid()))
        var findings: [Finding] = [], warnings: [String] = [], examined = 0, skipped = 0
        var logical: Int64 = 0, allocated: Int64 = 0, partial = false
        for trashRoot in roots {
            try Task.checkCancellation()
            guard examined < limits.maxFiles, findings.count < limits.maxResults, Date().timeIntervalSince(started) < limits.maxSeconds else { partial = true; break }
            guard Self.isSafeExternalTrashRoot(trashRoot) else { skipped += 1; if warnings.count < 20 { warnings.append("Skipped a redirected or unsafe external Trash folder.") }; continue }
            let remaining = ScanLimits(maxFiles: limits.maxFiles - examined, maxResults: limits.maxResults - findings.count, maxSeconds: limits.maxSeconds - Date().timeIntervalSince(started))
            do {
                let report = try await scan(.space, root: trashRoot, limits: remaining)
                findings += report.findings.map { Finding(snapshot: $0.snapshot, category: "External volume Trash", reason: "\(displayBytes($0.bytes)) on a mounted external volume. Restore or empty using Finder.", recoverable: false, measuredBytes: $0.measuredBytes, measuredAllocated: $0.measuredAllocated) }
                examined += report.examined; skipped += report.skipped; logical += report.totalLogicalBytes; allocated += report.totalAllocatedBytes; partial = partial || report.partial
                warnings += report.warnings.prefix(max(0, 19 - warnings.count))
            } catch { skipped += 1; if warnings.count < 20 { warnings.append("Could not inspect an external Trash folder: \(error.localizedDescription)") } }
        }
        if roots.isEmpty && warnings.count < 20 { warnings.append("No accessible external-volume Trash folders were found.") }
        if partial && warnings.count < 20 { warnings.append("External Trash review reached a scan budget. Results are partial.") }
        if warnings.count < 20 { warnings.append("Read-only review. Items are never selected for removal; use Finder to restore or empty Trash.") }
        return ScanReport(kind: .externalTrash, root: "/Volumes", findings: findings.sorted { $0.bytes > $1.bytes }, examined: examined, skipped: skipped, elapsed: Date().timeIntervalSince(started), partial: partial, warnings: warnings, totalLogicalBytes: logical, totalAllocatedBytes: allocated)
    }

    static func externalTrashRoots(volumes: [URL], userID: String) -> [URL] {
        volumes.map { $0.appendingPathComponent(".Trashes", isDirectory: true).appendingPathComponent(userID, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .sorted { $0.path < $1.path }
    }

    static func isSafeExternalTrashRoot(_ root: URL) -> Bool {
        let volume = root.deletingLastPathComponent().deletingLastPathComponent()
        let trash = root.deletingLastPathComponent()
        for url in [volume, trash, root] {
            guard let snapshot = try? FileSnapshot.capture(url), snapshot.directory,
                  let resolved = try? canonicalPath(url.path), resolved == (try? canonicalPath(url.standardizedFileURL.path)) else { return false }
        }
        return true
    }

    static func validBundleIdentifier(_ value: String) -> Bool {
        value.count <= 255 && value.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+$"#, options: .regularExpression) != nil
    }

    static func launchdScheduleDescription(_ plist: [String: Any]) -> String? {
        if let number = plist["StartInterval"] as? NSNumber,
           CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite,
           number.doubleValue > 0, number.doubleValue.rounded() == number.doubleValue {
            return "StartInterval: \(number.intValue) seconds"
        }
        let allowed: [String: ClosedRange<Int>] = ["Minute": 0...59, "Hour": 0...23, "Day": 1...31, "Weekday": 0...7, "Month": 1...12]
        func describe(_ value: Any) -> String? {
            guard let fields = value as? [String: Any], !fields.isEmpty,
                  fields.allSatisfy({ key, raw in
                      guard let range = allowed[key], let number = raw as? NSNumber,
                            CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite,
                            number.doubleValue.rounded() == number.doubleValue else { return false }
                      return range.contains(number.intValue)
                  }) else { return nil }
            return fields.keys.sorted().compactMap { key in
                (fields[key] as? NSNumber).map { "\(key)=\($0.intValue)" }
            }.joined(separator: ", ")
        }
        if let one = plist["StartCalendarInterval"], let text = describe(one) { return "StartCalendarInterval: \(text)" }
        if let list = plist["StartCalendarInterval"] as? [Any], !list.isEmpty {
            let entries = list.compactMap(describe)
            if entries.count == list.count { return "StartCalendarInterval: [\(entries.joined(separator: "; "))]" }
        }
        return nil
    }

    static let aiToolCategories: Set<String> = ["AI download cache", "AI cache"]

    static func targets(_ kind: ScanKind, root: URL) -> [(URL, String)] {
        func dirs(_ values: [(String, String)]) -> [(URL, String)] { values.map { (root.appendingPathComponent($0.0), $0.1) } }
        switch kind {
        case .cleanup: return dirs([("Library/Caches", "User caches"), ("Library/Logs", "User logs"), ("Library/Developer/Xcode/DerivedData", "Xcode derived data"), ("Library/Developer/Xcode/iOS Device Logs", "iOS logs"), (".cache/huggingface", "AI download cache"), (".cache/lm-studio", "AI cache")])
        case .firmware: return dirs([
            ("Library/iTunes/iPhone Software Updates", "iOS firmware"),
            ("Library/iTunes/iPad Software Updates", "iPadOS firmware")
        ])
        case .xcodeArchives: return dirs([("Library/Developer/Xcode/Archives", "Xcode archive")])
        case .simulatorDevices: return dirs([("Library/Developer/CoreSimulator/Devices", "Simulator device")])
        case .xcodeDeviceSupport: return dirs([
            ("Library/Developer/Xcode/iOS DeviceSupport", "iOS device support"),
            ("Library/Developer/Xcode/watchOS DeviceSupport", "watchOS device support")
        ])
        case .sharedLaunchJobs: return dirs([
            ("Library/LaunchAgents", "Shared launch agent"),
            ("Library/LaunchDaemons", "Shared launch daemon"),
            ("System/Library/LaunchAgents", "System launch agent"),
            ("System/Library/LaunchDaemons", "System launch daemon")
        ])
        case .deepCaches: return dirs([
            ("Library/Containers", "Sandboxed app cache"),
            ("Library/Caches/Google/Chrome", "Chrome cache"), ("Library/Caches/Microsoft Edge", "Edge cache"),
            ("Library/Caches/BraveSoftware", "Brave cache"), ("Library/Caches/Firefox", "Firefox cache"),
            ("Library/Application Support/Google/Chrome", "Chrome profile cache"),
            ("Library/Application Support/Microsoft Edge", "Edge profile cache"),
            ("Library/Application Support/BraveSoftware/Brave-Browser", "Brave profile cache"),
            ("Library/Application Support/Arc/User Data", "Arc profile cache"),
            ("Library/Application Support/Slack/Cache", "Slack cache"), ("Library/Application Support/Slack/Code Cache", "Slack code cache"),
            ("Library/Application Support/Discord/Cache", "Discord cache"), ("Library/Application Support/Discord/Code Cache", "Discord code cache"),
            ("Library/Application Support/Code/Cache", "VS Code cache"), ("Library/Application Support/Code/Code Cache", "VS Code code cache")
        ])
        case .privacy: return dirs([("Library/Safari", "Safari"), ("Library/Application Support/Google/Chrome", "Chrome"), ("Library/Application Support/Firefox", "Firefox"), ("Library/Application Support/Microsoft Edge", "Edge"), ("Library/Application Support/BraveSoftware/Brave-Browser", "Brave"), ("Library/Application Support/Arc/User Data", "Arc"), ("Library/Application Support/com.operasoftware.Opera", "Opera")])
        case .languages, .universalBinaries, .legacyBinaries: return [(root, "Application resources")]
        case .systemCaches: return dirs([("Library/Caches", "Shared caches")])
        case .systemLogs: return dirs([("Library/Logs", "System logs"), ("private/var/log", "System log files")])
        case .deletedUsers: return dirs([("Users/Deleted Users", "Deleted user archives")])
        case .slackDownloads: return [(root, "Slack export downloads")]
        case .preferences: return dirs([("Library/Preferences", "User preferences")])
        case .startup: return dirs([("Library/LaunchAgents", "User launch agents")])
        case .periodicJobs:
            let userAgents = root.path == "/" ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents") : root.appendingPathComponent("Library/LaunchAgents")
            return [
                (root.appendingPathComponent("System/Library/LaunchDaemons"), "System launch daemons"),
                (root.appendingPathComponent("Library/LaunchDaemons"), "Shared launch daemons"),
                (root.appendingPathComponent("Library/LaunchAgents"), "Shared launch agents"),
                (userAgents, "User launch agents")
            ]
        case .cloud: return dirs([("Library/CloudStorage", "File Provider storage"), ("Library/Mobile Documents/com~apple~CloudDocs", "iCloud Drive"), ("Dropbox", "Dropbox")])
        case .aiModels: return dirs([(".ollama/models", "Ollama models"), (".lmstudio/models", "LM Studio models"), (".cache/huggingface/hub", "Hugging Face models")])
        case .chatAttachments: return dirs([
            ("Library/Group Containers/group.net.whatsapp.WhatsApp.shared/Message/Media", "WhatsApp"),
            ("Library/Group Containers/group.net.whatsapp.WhatsAppSMB.shared/Message/Media", "WhatsApp Business"),
            ("Downloads/Telegram Desktop", "Telegram downloads"),
            ("Library/Messages/Attachments", "Messages"),
            ("Library/Application Support/Signal/attachments.noindex", "Signal"),
            ("Documents/Zoom", "Zoom recordings")
        ])
        case .mailAttachments: return dirs([("Library/Containers/com.apple.mail/Data/Library/Mail Downloads", "Mail downloads")])
        case .backups: return dirs([("Library/Application Support/MobileSync/Backup", "iOS backups")])
        case .trash: return dirs([(".Trash", "Trash")])
        case .plugins: return dirs([("Library/Audio/Plug-Ins", "Audio plugins")])
        case .security: return []
        default: return [(root, kind.rawValue)]
        }
    }
    static func openVerified(_ s: FileSnapshot) throws -> FileHandle {
        let url = URL(fileURLWithPath: s.path)
        let parent = try RecoveryStore.openDirectory(url.deletingLastPathComponent().path); defer { close(parent) }
        let fd = openat(parent, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw CareError.unsafePath }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, FileSnapshot.from(info, path: s.path) == s else { close(fd); throw CareError.changed }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    static func verify(_ h: FileHandle, _ s: FileSnapshot) throws {
        var info = stat()
        guard fstat(h.fileDescriptor, &info) == 0, FileSnapshot.from(info, path: s.path) == s else { throw CareError.changed }
    }
    static func digest(_ s: FileSnapshot, deadline: Date) throws -> String {
        let h = try openVerified(s); defer { try? h.close() }
        var sha = SHA256(), bytes: Int64 = 0
        while true {
            try Task.checkCancellation()
            guard Date() < deadline else { throw CocoaError(.userCancelled) }
            let data = try h.read(upToCount: 1_048_576) ?? Data()
            if data.isEmpty { break }
            bytes += Int64(data.count); guard bytes <= s.bytes else { throw CareError.changed }
            sha.update(data: data)
        }
        guard bytes == s.bytes else { throw CareError.changed }; try verify(h, s)
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: sha.finalize().flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
    }
    static func equal(_ a: FileSnapshot, _ b: FileSnapshot, deadline: Date) throws -> Bool {
        let l = try openVerified(a), r = try openVerified(b); defer { try? l.close(); try? r.close() }
        var count: Int64 = 0
        while true {
            try Task.checkCancellation(); guard Date() < deadline else { throw CocoaError(.userCancelled) }
            let x = try l.read(upToCount: 1_048_576) ?? Data(), y = try r.read(upToCount: 1_048_576) ?? Data()
            if x != y { return false }; count += Int64(x.count)
            guard count <= a.bytes else { throw CareError.changed }
            if x.isEmpty { break }
        }
        guard count == a.bytes else { throw CareError.changed }
        try verify(l, a); try verify(r, b); return true
    }
    static func imageHash(_ s: FileSnapshot) -> UInt64? {
        autoreleasepool {
            guard let h = try? openVerified(s) else { return nil }; defer { try? h.close() }
            // A bounded data read avoids URL-based decoding following a replaced parent directory.
            guard let data = try? h.read(upToCount: 50 * 1024 * 1024), (try? verify(h, s)) != nil,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= 20000, height <= 20000, width * height <= 100_000_000,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 256] as CFDictionary) else { return nil }
            var pixels = [UInt8](repeating: 0, count: 72)
            let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let ctx = CGContext(data: buffer.baseAddress, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 8)); return true
            }
            guard rendered else { return nil }
            var hash: UInt64 = 0
            for y in 0..<8 { for x in 0..<8 { hash = (hash << 1) | (pixels[y * 9 + x] > pixels[y * 9 + x + 1] ? 1 : 0) } }
            return hash
        }
    }
}
