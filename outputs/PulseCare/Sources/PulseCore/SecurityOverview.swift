import Foundation
import Security

public struct SecurityCheck: Identifiable, Sendable {
    public enum State: String, Sendable { case good, attention, unknown }
    public let id: String, title: String, state: State, detail: String
}

public enum SecurityOverview {
    public static func checks(run: CommandRunner) -> [SecurityCheck] {
        func check(_ id: String, _ title: String, _ tool: String, _ arguments: [String], on: String, off: String, good: String, attention: String) -> SecurityCheck {
            let text = ((try? run(tool, arguments)) ?? "").lowercased()
            if text.contains(on) { return SecurityCheck(id: id, title: title, state: .good, detail: good) }
            if text.contains(off) { return SecurityCheck(id: id, title: title, state: .attention, detail: attention) }
            return SecurityCheck(id: id, title: title, state: .unknown, detail: "macOS did not report a clear status.")
        }
        var result = [
            check("gatekeeper", "Gatekeeper", "/usr/sbin/spctl", ["--status"], on: "assessments enabled", off: "assessments disabled", good: "Apps from unknown developers are blocked.", attention: "Off. Any downloaded app can run."),
            check("sip", "System Integrity Protection", "/usr/bin/csrutil", ["status"], on: "status: enabled", off: "status: disabled", good: "System files are protected.", attention: "Off. It can only be turned on from macOS Recovery."),
            check("firewall", "Firewall", "/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], on: "is enabled", off: "is disabled", good: "Incoming connections are filtered.", attention: "Off. Incoming connections are not filtered."),
            check("filevault", "FileVault", "/usr/bin/fdesetup", ["status"], on: "filevault is on", off: "filevault is off", good: "The startup disk is encrypted.", attention: "Off. A stolen Mac could expose your files."),
            check("profiles", "Configuration profiles", "/usr/bin/profiles", ["list"], on: "no configuration profiles", off: "profileidentifier", good: "None installed for your account.", attention: "Profiles are installed. Review them in System Settings > General > Device Management.")
        ]
        let xprotect = URL(fileURLWithPath: "/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist")
        let version = (try? Scanner.readPlist(xprotect))?["CFBundleShortVersionString"] as? String
        result.append(SecurityCheck(id: "xprotect", title: "XProtect", state: version == nil ? .unknown : .good, detail: version.map { "Apple’s built-in malware protection, version \($0)." } ?? "The version could not be read."))
        return result
    }
    public static func turnOnFirewall() throws {
        _ = try SystemCommand.output("/usr/bin/osascript", ["-e", "do shell script \"/usr/libexec/ApplicationFirewall/socketfilterfw --setglobalstate on\" with administrator privileges"], timeout: 300)
    }
}

extension Scanner {
    /// Distinctive names of known Mac adware and malware. Only whole words match, so similar names are not flagged.
    static let knownAdware: Set<String> = ["genieo", "vsearch", "pcvark", "mackeeper", "advancedmaccleaner", "mughthesec", "searchmine", "bundlore", "pirrit", "adload", "shlayer",
                                           "crossrider", "installmac", "searchbaron", "chumsearch", "maxofferdeal", "operativeupdate", "bnodlero", "safefinder", "mapsassistant", "xcsset", "cloudmensis", "atomicstealer", "metastealer", "silversparrow"]
    static func adwareName(in name: String) -> String? {
        name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).first(where: knownAdware.contains)
    }

    func securityReview(home: URL) async throws -> ScanReport {
        let started = Date(), fm = FileManager.default, home = URL(fileURLWithPath: try canonicalPath(home.path))
        let isRealHome = home.path == (try? canonicalPath(fm.homeDirectoryForCurrentUser.path))
        var findings: [Finding] = [], examined = 0, skipped = 0
        func children(_ url: URL) -> [URL] { ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted().map { url.appendingPathComponent($0) } }
        func add(_ url: URL, _ category: String, _ reason: String, movable: Bool = false) {
            guard let s = try? FileSnapshot.capture(url) else { skipped += 1; return }
            guard !findings.contains(where: { $0.path == s.path }) else { return }
            findings.append(Finding(snapshot: s, category: category, reason: reason, recoverable: movable && (!s.directory || url.pathExtension == "app")))
        }
        let jobs = [home.appendingPathComponent("Library/LaunchAgents")] + (isRealHome ? ["/Library/LaunchAgents", "/Library/LaunchDaemons"].map { URL(fileURLWithPath: $0) } : [])
        let own = ["Library/Application Support", "Applications", "Downloads"].map { home.appendingPathComponent($0) }
        let shared = isRealHome ? ["/Applications", "/Library/Application Support", "/Library/PrivilegedHelperTools"].map { URL(fileURLWithPath: $0) } : []
        for folder in jobs + own + shared {
            for url in children(folder) {
                try Task.checkCancellation(); examined += 1
                if let name = Self.adwareName(in: url.lastPathComponent) {
                    add(url, "Name of known adware", "The name matches \(name). This is a name match only, so check what it is before you move it.", movable: own.contains(folder))
                }
            }
        }
        for url in jobs.flatMap(children) where url.pathExtension == "plist" {
            try Task.checkCancellation(); await Task.yield()
            guard let job = try? Self.readPlist(url), let program = job["Program"] as? String ?? (job["ProgramArguments"] as? [String])?.first,
                  program.hasPrefix("/"), fm.fileExists(atPath: program) else { continue }
            if let problem = Self.signatureProblem(URL(fileURLWithPath: program)) {
                add(url, "Startup program to review", "\(problem) Program: \(program). Homebrew and developer tools often look like this.")
            }
        }
        for browser in ["Google/Chrome", "Microsoft Edge", "BraveSoftware/Brave-Browser", "Arc/User Data", "com.operasoftware.Opera"] {
            for profile in children(home.appendingPathComponent("Library/Application Support/" + browser)) where profile.lastPathComponent == "Default" || profile.lastPathComponent.hasPrefix("Profile ") {
                for folder in children(profile.appendingPathComponent("Extensions")) {
                    try Task.checkCancellation(); examined += 1
                    guard let version = children(folder).last(where: { fm.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) }),
                          let manifest = Self.json(version.appendingPathComponent("manifest.json")), Self.readsEverySite(manifest) else { continue }
                    add(folder, "Extension that can read every website", "\(Self.extensionName(manifest, in: version)) • \(browser) • \(profile.lastPathComponent). Remove it in the browser if you don’t recognize it.")
                }
            }
        }
        return ScanReport(kind: .securityReview, root: home.path, findings: findings, examined: examined, skipped: skipped, elapsed: Date().timeIntervalSince(started), partial: false,
                          warnings: ["This is not a virus scan. An empty list does not prove that this Mac is free of malware."],
                          totalLogicalBytes: 0, totalAllocatedBytes: 0)
    }
    private static func signatureProblem(_ program: URL) -> String? {
        let status = AppCodeIntegrity.check(program)
        if status == errSecCSUnsigned { return "The program has no signature." }
        if status != errSecSuccess { return "The program’s signature check failed." }
        var code: SecStaticCode?, info: CFDictionary?
        guard SecStaticCodeCreateWithPath(program as CFURL, SecCSFlags(), &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let flags = (info as? [String: Any])?[kSecCodeInfoFlags as String] as? UInt32 else { return nil }
        return flags & 0x2 != 0 ? "The program’s signature does not name a developer." : nil
    }
    private static func json(_ url: URL) -> [String: Any]? {
        guard let s = try? FileSnapshot.capture(url), !s.directory, s.bytes <= 4_194_304, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
    private static func readsEverySite(_ manifest: [String: Any]) -> Bool {
        let scripts = (manifest["content_scripts"] as? [[String: Any]] ?? []).flatMap { $0["matches"] as? [String] ?? [] }
        let declared = ["permissions", "host_permissions"].flatMap { (manifest[$0] as? [Any] ?? []).compactMap { $0 as? String } }
        return !Set(scripts + declared).isDisjoint(with: ["<all_urls>", "*://*/*", "https://*/*", "http://*/*"])
    }
    private static func extensionName(_ manifest: [String: Any], in folder: URL) -> String {
        let name = manifest["name"] as? String ?? "Unnamed extension"
        guard name.hasPrefix("__MSG_"), name.hasSuffix("__"), let locale = manifest["default_locale"] as? String, !locale.contains("/"),
              let messages = json(folder.appendingPathComponent("_locales/\(locale)/messages.json")) else { return name }
        let key = name.dropFirst(6).dropLast(2).lowercased()
        return (messages.first { $0.key.lowercased() == key }?.value as? [String: Any])?["message"] as? String ?? name
    }
}
