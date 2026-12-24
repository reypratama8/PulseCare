import Foundation

public struct AppUpdate: Identifiable, Sendable {
    public enum Source: String, Sendable { case appStore = "App Store", developer = "Developer’s feed", homebrew = "Homebrew" }
    public var id: String { source.rawValue + name + (app?.path ?? "") }
    public let name: String, current: String, latest: String, source: Source
    public var app: URL? = nil
    public var storePage: URL? = nil
    public var brew: String? = nil
}
public struct UpdateReport: Sendable {
    public var updates: [AppUpdate] = []
    public var checked = 0
    /// Apps that declare no App Store receipt or secure update feed.
    public var unsupported: [String] = []
    /// Apps whose source did not answer. They may still have updates.
    public var failed: [String] = []
}

public enum AppUpdates {
    public typealias Fetch = @Sendable (URL) async throws -> Data
    static let brews = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
    public static var installedBrews: [String] { brews.filter { FileManager.default.isExecutableFile(atPath: $0) } }

    @Sendable public static func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12); request.httpShouldHandleCookies = false
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 10_485_760 else { throw URLError(.badServerResponse) }
        return data
    }

    public static func check(folders: [URL], brews: [String] = installedBrews, country: String = Locale.current.region?.identifier ?? "US", fetch: @escaping Fetch = fetch) async -> UpdateReport {
        let apps = folders.flatMap { folder in ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".app") }.map { folder.appendingPathComponent($0) } }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
        var report = UpdateReport()
        await withTaskGroup(of: (String, Outcome).self) { group in
            var waiting = apps.makeIterator()
            func next() { if let app = waiting.next() { group.addTask { (app.deletingPathExtension().lastPathComponent, await check(app, country: country, fetch: fetch)) } } }
            for _ in 0..<8 { next() }
            for await (name, outcome) in group {
                switch outcome {
                case .current: report.checked += 1
                case .update(let update): report.checked += 1; report.updates.append(update)
                case .unsupported: report.unsupported.append(name)
                case .failed: report.failed.append(name)
                }
                if !Task.isCancelled { next() }
            }
        }
        for brew in brews where !Task.isCancelled {
            do {
                let text = try SystemCommand.output(brew, ["outdated", "--cask", "--greedy", "--json=v2"], timeout: 300, mergeErrors: false)
                let known = Set(report.updates.map { $0.name.lowercased().replacingOccurrences(of: " ", with: "-") })
                report.updates += brewUpdates(text, brew: brew).filter { !known.contains($0.name) }
            } catch { report.failed.append("Homebrew") }
        }
        report.updates.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        report.unsupported.sort(); report.failed.sort()
        return report
    }
    private enum Outcome: Sendable { case current, update(AppUpdate), unsupported, failed }
    private static func check(_ app: URL, country: String, fetch: Fetch) async -> Outcome {
        guard let info = try? Scanner.readPlist(app.appendingPathComponent("Contents/Info.plist")), let id = info["CFBundleIdentifier"] as? String, !id.hasPrefix("com.apple."),
              let current = info["CFBundleShortVersionString"] as? String else { return .unsupported }
        let name = app.deletingPathExtension().lastPathComponent
        do {
            if FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/_MASReceipt/receipt").path) {
                var parts = URLComponents(string: "https://itunes.apple.com/lookup")!
                parts.queryItems = [URLQueryItem(name: "bundleId", value: id), URLQueryItem(name: "entity", value: "macSoftware"), URLQueryItem(name: "country", value: country)]
                let reply = try JSONSerialization.jsonObject(with: try await fetch(parts.url!)) as? [String: Any]
                guard let result = (reply?["results"] as? [[String: Any]])?.first, let latest = result["version"] as? String, let track = result["trackId"] as? Int else { return .failed }
                if let minimum = result["minimumOsVersion"] as? String, isOlder(system, minimum) { return .current }
                return isOlder(current, latest) ? .update(AppUpdate(name: name, current: current, latest: latest, source: .appStore, app: app, storePage: URL(string: "macappstore://apps.apple.com/app/id\(track)"))) : .current
            }
            guard let feed = (info["SUFeedURL"] as? String).flatMap(URL.init(string:)), feed.scheme?.lowercased() == "https" else { return .unsupported }
            guard let latest = newest(in: try await fetch(feed), installed: current, build: info["CFBundleVersion"] as? String, system: system) else { return .current }
            return .update(AppUpdate(name: name, current: current, latest: latest, source: .developer, app: app))
        } catch { return .failed }
    }
    private static var system: String { let v = ProcessInfo.processInfo.operatingSystemVersion; return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" }

    static func isOlder(_ a: String, _ b: String) -> Bool {
        let left = numbers(a), right = numbers(b)
        for i in 0..<max(left.count, right.count) {
            let x = i < left.count ? left[i] : 0, y = i < right.count ? right[i] : 0
            if x != y { return x < y }
        }
        return false
    }
    private static func numbers(_ version: String) -> [Int] { version.split { !("0"..."9").contains($0) }.map { Int($0) ?? Int.max } }
    private static func isPrerelease(_ version: String) -> Bool { version.range(of: #"alpha|beta|rc|dev|\db\d"#, options: [.regularExpression, .caseInsensitive]) != nil }

    /// Returns the newest stable version in a Sparkle feed that this Mac can run, if it is newer than the installed one.
    static func newest(in feed: Data, installed: String, build: String?, system: String) -> String? {
        let reader = FeedReader(), parser = XMLParser(data: feed); parser.delegate = reader; parser.parse()
        return reader.items.filter { item in
            guard item.channel == nil, !isPrerelease(item.short ?? item.build ?? ""), item.minimumSystem.map({ !isOlder(system, $0) }) ?? true else { return false }
            // Build numbers are only comparable with build numbers.
            if let build, let newer = item.build { return isOlder(build, newer) }
            return item.short.map { isOlder(installed, $0) } ?? false
        }.max { a, b in
            if let x = a.build, let y = b.build { return isOlder(x, y) }
            return isOlder(a.short ?? "", b.short ?? "")
        }.flatMap { $0.short ?? $0.build }
    }
    static func brewUpdates(_ text: String, brew: String) -> [AppUpdate] {
        guard let start = text.range(of: "{\"") ?? text.range(of: "{\n"), let reply = try? JSONSerialization.jsonObject(with: Data(text[start.lowerBound...].utf8)) as? [String: Any] else { return [] }
        return (reply["casks"] as? [[String: Any]] ?? []).compactMap { cask in
            guard let token = cask["name"] as? String, isSafe(token), let latest = cask["current_version"] as? String else { return nil }
            return AppUpdate(name: token, current: (cask["installed_versions"] as? [String])?.first ?? "Unknown", latest: latest, source: .homebrew, brew: brew)
        }
    }
    private static func isSafe(_ token: String) -> Bool { token.range(of: #"^[a-z0-9][a-z0-9@._+-]*$"#, options: .regularExpression) != nil }
    public static func upgradeWithHomebrew(_ update: AppUpdate) throws -> String {
        guard let brew = update.brew, brews.contains(brew), isSafe(update.name) else { throw CareError.outOfScope }
        do { return try SystemCommand.output(brew, ["upgrade", "--cask", update.name], timeout: 1800) }
        catch { throw ActionError("Homebrew could not update \(update.name). If it needs your password, run this in Terminal: brew upgrade --cask \(update.name)\n\(error.localizedDescription.suffix(800))") }
    }
}

private final class FeedReader: NSObject, XMLParserDelegate {
    struct Item { var build: String?, short: String?, channel: String?, minimumSystem: String? }
    var items: [Item] = []
    private var item: Item?, text = ""
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        if name == "item" { item = Item() }
        if name == "enclosure" {
            if let build = attributes["sparkle:version"] { item?.build = build }
            if let short = attributes["sparkle:shortVersionString"] { item?.short = short }
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "sparkle:version": item?.build = value
        case "sparkle:shortVersionString": item?.short = value
        case "sparkle:channel": item?.channel = value
        case "sparkle:minimumSystemVersion": item?.minimumSystem = value
        case "item": if let item { items.append(item) }; item = nil
        default: break
        }
    }
}
