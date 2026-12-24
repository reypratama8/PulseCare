import Foundation

/// Download and build caches of developer tools. Only these exact folders are listed or moved.
/// The list follows PureMac's (MIT) and the tools named by CleanMyMac CLI's readme.
public enum DevCaches {
    static let roots: [(path: String, name: String)] = [
        ("go/pkg/mod", "Go modules"), ("Library/Caches/go-build", "Go build cache"),
        (".gradle/caches", "Gradle caches"), (".gradle/wrapper/dists", "Gradle downloads"),
        (".npm/_cacache", "npm cache"), ("Library/Caches/Yarn", "Yarn cache"), ("Library/pnpm/store", "pnpm store"),
        (".bun/install/cache", "Bun cache"), ("Library/Caches/deno", "Deno cache"), (".cache/deno", "Deno cache"),
        (".cache/uv", "uv cache"), ("Library/Caches/uv", "uv cache"),
        ("Library/Caches/pip", "pip cache"), (".cache/pip", "pip cache"),
        ("Library/Caches/pypoetry", "Poetry cache"), (".cache/pypoetry", "Poetry cache"),
        ("Library/Caches/CocoaPods", "CocoaPods cache"), ("Library/Caches/org.swift.swiftpm", "Swift package cache"),
        (".cargo/registry/cache", "Cargo downloads"), (".cargo/registry/index", "Cargo index"),
        (".cargo/git/db", "Cargo git data"), (".cargo/git/checkouts", "Cargo git checkouts"),
        (".pub-cache/hosted", "Dart packages"), (".pub-cache/git", "Dart git packages"),
        ("Library/Caches/ms-playwright", "Playwright browsers"), (".cache/ms-playwright", "Playwright browsers"),
        (".cache/puppeteer", "Puppeteer browsers"),
        ("Library/Caches/node-gyp", "node-gyp headers"), (".cache/node-gyp", "node-gyp headers"),
        ("Library/Caches/electron", "Electron downloads"), ("Library/Caches/electron-builder", "Electron Builder cache"),
        ("Library/Caches/mise", "mise cache"),
        (".m2/repository", "Maven repository"), (".nuget/packages", "NuGet packages")
    ]
    /// These can also hold packages you built yourself, which cannot be downloaded again.
    private static let mayHoldLocalBuilds: Set<String> = [".m2/repository", ".nuget/packages"]

    static func isRoot(_ url: URL, roots homes: [URL]) -> Bool {
        homes.contains { home in
            guard let base = try? canonicalPath(home.path) else { return false }
            return roots.contains { url.path == base + "/" + $0.path }
        }
    }
    public static func isGradle(_ path: String) -> Bool { path.contains("/.gradle/") }
    static func isGradleRunning(_ commandLines: [String]) -> Bool {
        commandLines.contains { line in
            ["GradleDaemon", "GradleWrapperMain", "GradleWorkerMain", "org.gradle.launcher.GradleMain"].contains { line.contains($0) }
        }
    }
    /// An unreadable process list counts as running.
    public static func isGradleRunning() -> Bool {
        guard let output = try? SystemCommand.output("/bin/ps", ["-axo", "command="], timeout: 10) else { return true }
        return isGradleRunning(output.split(separator: "\n").map(String.init))
    }

    static func scan(home: URL, limits: ScanLimits) throws -> ScanReport {
        let started = Date(), home = try canonicalPath(home.path), deadline = started.addingTimeInterval(limits.maxSeconds)
        var findings: [Finding] = []
        for (index, (relative, name)) in roots.enumerated() {
            try Task.checkCancellation()
            ScanProgress.send("Measuring developer caches", done: index, total: roots.count)
            let url = URL(fileURLWithPath: home + "/" + relative)
            // A cache reached through a link is left alone.
            guard (try? canonicalPath(url.path)) == url.path, let snapshot = try? FileSnapshot.capture(url), snapshot.directory else { continue }
            let note = mayHoldLocalBuilds.contains(relative)
                ? "Can also hold packages you built yourself. Check before moving it."
                : "Downloaded or built again when needed. Quit the tool that uses it first."
            findings.append(try Scanner.measured(Finding(snapshot: snapshot, category: name, reason: note), deadline: deadline))
        }
        findings = findings.filter { $0.measuredBytes != 0 }.sorted { $0.bytes > $1.bytes }
        return ScanReport(kind: .devCaches, root: home, findings: findings, examined: roots.count, skipped: 0,
                          elapsed: Date().timeIntervalSince(started), partial: false, warnings: [],
                          totalLogicalBytes: findings.reduce(0) { $0 + $1.bytes },
                          totalAllocatedBytes: findings.reduce(0) { $0 + ($1.measuredAllocated ?? 0) })
    }
}
