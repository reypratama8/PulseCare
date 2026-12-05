import Foundation
import Darwin
import IOKit.ps

public struct HealthSnapshot: Codable, Sendable {
    public let captured: Date
    public let physicalMemory: Int64
    public let usedMemory: Int64
    public let compressedMemory: Int64
    public let cpuPercent: Double
    public let diskTotal: Int64
    public let diskAvailable: Int64
    public let battery: String
    public let processes: String
    public let notes: [String]
    public static func capture() async -> HealthSnapshot {
        let first = cpuTicks()
        try? await Task.sleep(nanoseconds: 150_000_000)
        let second = cpuTicks()
        let total = zip(first, second).map { Double($1 &- $0) }.reduce(0, +)
        let idle = Double(second[3] &- first[3])
        var vm = vm_statistics64_data_t(), count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vm) { ptr in ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) } }
        let page = Int64(vm_kernel_page_size)
        let physical = Int64(ProcessInfo.processInfo.physicalMemory)
        let used = min(physical, (Int64(vm.active_count) + Int64(vm.wire_count) + Int64(vm.compressor_page_count)) * page)
        let volume = try? FileManager.default.homeDirectoryForCurrentUser.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        var notes = ["Memory use is an estimate (active + wired + compressor), not Activity Monitor's exact accounting."]
        if result != KERN_SUCCESS { notes.append("VM statistics are unavailable.") }
        let processes: String
        do { processes = try await Task.detached(priority: .utility) { try SystemCommand.output("/bin/ps", ["-axo", "pid=,pcpu=,rss=,comm=", "-r"], timeout: 5).split(separator: "\n").prefix(12).joined(separator: "\n") }.value }
        catch { processes = "Process inventory unavailable: \(error.localizedDescription)" }
        return HealthSnapshot(captured: Date(), physicalMemory: physical, usedMemory: result == KERN_SUCCESS ? used : 0,
                              compressedMemory: Int64(vm.compressor_page_count) * page,
                              cpuPercent: total > 0 ? max(0, min(100, (total - idle) / total * 100)) : 0,
                              diskTotal: Int64(volume?.volumeTotalCapacity ?? 0), diskAvailable: volume?.volumeAvailableCapacityForImportantUsage ?? 0,
                              battery: batteryInfo(), processes: processes, notes: notes)
    }
    private static func cpuTicks() -> [UInt32] {
        var cpu = host_cpu_load_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &cpu) { ptr in ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) } }
        guard result == KERN_SUCCESS else { return [0, 0, 0, 0] }
        // Darwin order is user, system, idle, nice; return idle last for the delta formula.
        return [cpu.cpu_ticks.0, cpu.cpu_ticks.1, cpu.cpu_ticks.3, cpu.cpu_ticks.2]
    }
    private static func batteryInfo() -> String {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef], !sources.isEmpty else { return "No battery / desktop power" }
        return sources.compactMap { source -> String? in
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else { return nil }
            let current = d[kIOPSCurrentCapacityKey] as? Int ?? 0, maxCapacity = d[kIOPSMaxCapacityKey] as? Int ?? 0
            return "\(maxCapacity > 0 ? current * 100 / maxCapacity : 0)% • \(d[kIOPSPowerSourceStateKey] as? String ?? "Unknown") • \(d[kIOPSBatteryHealthKey] as? String ?? "Health unavailable")"
        }.joined(separator: "\n")
    }
}

enum SystemCommand {
    static func output(_ executable: String, _ arguments: [String], timeout: Double) throws -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: executable); p.arguments = arguments
        p.standardOutput = pipe; p.standardError = pipe
        try p.run()
        let expired = DispatchSemaphore(value:0)
        let expiration = DispatchWorkItem {
            guard p.isRunning else { return }
            expired.signal()
            p.terminate()
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+0.25) {
                if p.isRunning { kill(p.processIdentifier,SIGKILL) }
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: expiration)
        defer { expiration.cancel(); try? pipe.fileHandleForReading.close() }
        var data = Data()
        var truncated = false
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            if data.count + chunk.count > 1_048_576 { truncated = true }
            if data.count < 1_048_576 { data.append(chunk.prefix(1_048_576 - data.count)) }
        }
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self) + (truncated ? "\nOutput truncated at 1 MiB." : "")
        if expired.wait(timeout:.now()) == .success {
            throw NSError(domain:"PulseCare.Command",code:Int(ETIMEDOUT),userInfo:[NSLocalizedDescriptionKey:"Command timed out after \(timeout) seconds.\n\(text)"])
        }
        guard p.terminationStatus == 0 else { throw NSError(domain: "PulseCare.Command", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: text.isEmpty ? "Command failed or timed out." : text]) }
        return text
    }
}

public enum MaintenanceAction: String, CaseIterable, Identifiable {
    case verifyDisk, flushDNS, reindexSpotlight
    public var id: String { rawValue }
    public var title: String { switch self { case .verifyDisk: return "Verify startup disk"; case .flushDNS: return "Flush DNS cache"; case .reindexSpotlight: return "Rebuild Spotlight index" } }
    public var explanation: String { switch self {
    case .verifyDisk: return "Runs read-only disk verification. No repair or removal is performed."
    case .flushDNS: return "Clears resolver caches. macOS will ask for administrator authorization."
    case .reindexSpotlight: return "Rebuilds the startup volume's Spotlight index. Indexing can use substantial CPU for hours. macOS will ask for administrator authorization."
    } }
    public func run() async throws -> String {
        switch self {
        case .verifyDisk: return try await Task.detached(priority: .utility) { try SystemCommand.output("/usr/sbin/diskutil", ["verifyVolume", "/"], timeout: 120) }.value
        case .flushDNS, .reindexSpotlight:
            // Only fixed, audited strings reach the system authorization prompt.
            let command = self == .flushDNS ? "/usr/bin/dscacheutil -flushcache && /usr/bin/killall -HUP mDNSResponder" : "/usr/bin/mdutil -E /"
            let script = "do shell script \"\(command)\" with administrator privileges"
            return try await Task.detached(priority: .utility) { try SystemCommand.output("/usr/bin/osascript", ["-e", script], timeout: 180) }.value
        }
    }
}
