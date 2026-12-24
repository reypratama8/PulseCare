import Foundation
import Darwin
import IOKit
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
    public let network: NetworkCounters
    public let topProcesses: [ProcessUsage]
    public let batteryState: BatteryState?
    public var memoryFraction: Double { physicalMemory > 0 ? Double(usedMemory) / Double(physicalMemory) : 0 }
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
        var top: [ProcessUsage] = []
        do {
            let text = try await Task.detached(priority: .utility) { try SystemCommand.output("/bin/ps", ["-axo", "pid=,uid=,pcpu=,rss=,comm=", "-r"], timeout: 5) }.value
            top = Array(ProcessUsage.parse(text, user: getuid(), current: getpid()).prefix(12))
            processes = top.map { "\($0.pid) \($0.cpu) \($0.memoryBytes / 1024) \($0.path)" }.joined(separator: "\n")
        } catch { processes = "Process inventory unavailable: \(error.localizedDescription)" }
        return HealthSnapshot(captured: Date(), physicalMemory: physical, usedMemory: result == KERN_SUCCESS ? used : 0,
                              compressedMemory: Int64(vm.compressor_page_count) * page,
                              cpuPercent: total > 0 ? max(0, min(100, (total - idle) / total * 100)) : 0,
                              diskTotal: Int64(volume?.volumeTotalCapacity ?? 0), diskAvailable: volume?.volumeAvailableCapacityForImportantUsage ?? 0,
                              battery: batteryInfo(), processes: processes, notes: notes,
                              network: .read(), topProcesses: top, batteryState: .read())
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
            return (["\(maxCapacity > 0 ? current * 100 / maxCapacity : 0)%", d[kIOPSPowerSourceStateKey] as? String,
                     d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType ? batteryWear() : nil] as [String?]).compactMap { $0 }.joined(separator: " • ")
        }.joined(separator: "\n")
    }
    /// macOS no longer fills in the power source's own health value, so this reads what the battery reports.
    private static func batteryWear() -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        func value(_ key: String) -> Any? { IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
        // Where the capacities are kept differs between Macs.
        let details = value("BatteryData") as? [String: Any]
        return batteryWear(full: value("NominalChargeCapacity") ?? details?["NominalChargeCapacity"],
                           design: value("DesignCapacity") ?? details?["DesignCapacity"], cycles: value("CycleCount"))
    }
    static func batteryWear(full: Any?, design: Any?, cycles: Any?) -> String? {
        var parts: [String] = []
        if let full = full as? Int, let design = design as? Int, full > 0, design > 0 { parts.append("Maximum capacity \(min(100, full * 100 / design))%") }
        if let cycles = cycles as? Int, cycles >= 0 { parts.append(counted(cycles, "charge cycle")) }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }
}

public enum SystemCommand {
    /// For short commands that only read a status or act on one item.
    public static func run(_ tool: String, _ arguments: [String]) throws -> String { try output(tool, arguments, timeout: 60) }
    static func output(_ executable: String, _ arguments: [String], timeout: Double, environment: [String: String]? = nil, mergeErrors: Bool = true, limit: Int = 1_048_576) throws -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: executable); p.arguments = arguments
        p.standardOutput = pipe; p.standardError = mergeErrors ? pipe : FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        if let environment { p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 } }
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
            if data.count + chunk.count > limit { truncated = true }
            if data.count < limit { data.append(chunk.prefix(limit - data.count)) }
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
