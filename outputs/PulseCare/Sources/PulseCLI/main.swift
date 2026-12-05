import Foundation
import PulseCore
import Darwin

@main struct PulseCLI {
    static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            func emit<T: Encodable>(_ value: T) throws { print(String(decoding: try encoder.encode(value), as: UTF8.self)) }
            switch args.first {
            case "features": try emit(FeatureCatalog.all)
            case "scan":
                if args.count == 2, args[1] == "externalTrash" {
                    try emit(await Scanner().externalTrashInventory())
                    break
                }
                guard args.count >= 4, let kind = ScanKind(rawValue: args[1]), args[2] == "--root" else { throw CLIError.usage }
                guard kind != .externalTrash else { throw CLIError.usage }
                let root = URL(fileURLWithPath: args[3])
                guard FileManager.default.fileExists(atPath: root.path) else { throw CLIError.missing }
                let report = try await Scanner().scan(kind, root: root)
                try emit(report)
            case "health": try emit(await HealthSnapshot.capture())
            case "benchmark":
                guard args.count == 3, args[1] == "--root" else { throw CLIError.usage }
                let start = ResourceSample.capture(), clock = Date()
                let report = try await Scanner().scan(.duplicates, root: URL(fileURLWithPath: args[2]))
                let finish = ResourceSample.capture()
                struct Benchmark: Encodable { let wallSeconds: Double; let report: ScanReport; let before: ResourceSample; let after: ResourceSample }
                try emit(Benchmark(wallSeconds: Date().timeIntervalSince(clock), report: report, before: start, after: finish))
            case "idle": try emit(await IdleMeasurement.measure())
            default:
                print("""
                PulseCare command line — read-only diagnostics
                  pulsectl features
                  pulsectl health
                  pulsectl benchmark --root <fixture folder>
                  pulsectl idle
                  pulsectl scan <kind> --root <absolute folder>
                  pulsectl scan externalTrash
                Kinds: \(ScanKind.allCases.map(\.rawValue).joined(separator: ", "))
                Results are bounded and may be partial. No CLI command removes files.
                """)
                if !args.isEmpty { exit(2) }
            }
        } catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
    }
    enum CLIError: LocalizedError {
        case usage, missing
        var errorDescription: String? { self == .missing ? "Root folder does not exist." : "Usage: pulsectl scan <kind> --root <folder>" }
    }
}
