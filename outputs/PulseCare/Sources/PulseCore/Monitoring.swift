import Foundation
import Darwin
import IOKit.ps

public struct NetworkCounters: Codable, Sendable, Equatable {
    public let received: UInt64, sent: UInt64
    public init(received: UInt64, sent: UInt64) { self.received = received; self.sent = sent }
    /// Bytes per second. Counters restart when an interface reconnects, which counts as zero.
    public func rate(since old: NetworkCounters, seconds: Double) -> (received: Int64, sent: Int64) {
        func rate(_ new: UInt64, _ old: UInt64) -> Int64 { new >= old && seconds > 0 ? Int64(Double(new - old) / seconds) : 0 }
        return (rate(received, old.received), rate(sent, old.sent))
    }
    /// Totals for Wi-Fi and Ethernet. VPN traffic already passes through them.
    static func read() -> NetworkCounters {
        var query: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0], length = 0
        guard sysctl(&query, 6, nil, &length, nil, 0) == 0 else { return NetworkCounters(received: 0, sent: 0) }
        var buffer = [UInt8](repeating: 0, count: length), received: UInt64 = 0, sent: UInt64 = 0
        guard sysctl(&query, 6, &buffer, &length, nil, 0) == 0 else { return NetworkCounters(received: 0, sent: 0) }
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(message.ifm_index), &name) != nil, String(cString: name).hasPrefix("en") {
                        received += message.ifm_data.ifi_ibytes; sent += message.ifm_data.ifi_obytes
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }
        return NetworkCounters(received: received, sent: sent)
    }
}

public struct BatteryState: Codable, Sendable, Equatable {
    public let percent: Int, onBattery: Bool
    public init(percent: Int, onBattery: Bool) { self.percent = percent; self.onBattery = onBattery }
    static func read() -> BatteryState? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any], d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Int, let maximum = d[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            return BatteryState(percent: current * 100 / maximum, onBattery: d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue)
        }
        return nil
    }
}

public struct ProcessUsage: Codable, Sendable, Identifiable {
    public var id: Int32 { pid }
    public let pid: Int32, path: String, cpu: Double, memoryBytes: Int64
    /// Only the user's own programs outside macOS itself.
    public let canQuit: Bool
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
    static func parse(_ text: String, user: uid_t, current: Int32) -> [ProcessUsage] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard parts.count == 5, let pid = Int32(parts[0]), let owner = uid_t(parts[1]), let cpu = Double(parts[2]), let rss = Int64(parts[3]) else { return nil }
            let path = String(parts[4])
            let system = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
            return ProcessUsage(pid: pid, path: path, cpu: cpu, memoryBytes: rss * 1024, canQuit: owner == user && owner != 0 && pid != current && path.hasPrefix("/") && !system)
        }
    }
    /// True if this number still belongs to the same program. macOS reuses numbers after a program ends.
    public var isSameProgram: Bool {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        func resolved(_ value: String) -> String { URL(fileURLWithPath: value).resolvingSymlinksInPath().path }
        return resolved(String(cString: buffer)) == resolved(path)
    }
    public func signal(force: Bool) throws {
        guard canQuit else { throw CareError.outOfScope }
        guard isSameProgram else { throw ActionError("\(name) is no longer running. Refresh the list.") }
        guard kill(pid, force ? SIGKILL : SIGTERM) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPERM) }
    }
}

public struct HealthIssue: Identifiable, Sendable {
    public let id: String, title: String, detail: String
    public static func find(diskFree: Int64, diskTotal: Int64, memoryFraction: Double, recentCPU: [Double], battery: BatteryState?) -> [HealthIssue] {
        var issues: [HealthIssue] = []
        if diskTotal > 0, diskFree < 15_000_000_000 || Double(diskFree) / Double(diskTotal) < 0.08 {
            issues.append(HealthIssue(id: "disk", title: "The disk is almost full", detail: "\(displayBytes(diskFree)) left. Run a Cleanup scan to find space."))
        }
        if memoryFraction > 0.95 { issues.append(HealthIssue(id: "memory", title: "Memory is almost full", detail: "Close apps you are not using.")) }
        if recentCPU.count >= 3, recentCPU.suffix(3).allSatisfy({ $0 > 90 }) { issues.append(HealthIssue(id: "cpu", title: "The processor is very busy", detail: "Check the busiest apps in Health.")) }
        if let battery, battery.onBattery, battery.percent <= 10 { issues.append(HealthIssue(id: "battery", title: "The battery is low", detail: "\(battery.percent)% left. Connect the charger.")) }
        return issues
    }
    public static func find(_ snapshot: HealthSnapshot, recentCPU: [Double]) -> [HealthIssue] {
        find(diskFree: snapshot.diskAvailable, diskTotal: snapshot.diskTotal, memoryFraction: snapshot.memoryFraction, recentCPU: recentCPU, battery: snapshot.batteryState)
    }
    /// The same alert is repeated after six hours at the earliest.
    public static func due(_ issues: [HealthIssue], lastSent: [String: Date], now: Date) -> [HealthIssue] {
        issues.filter { issue in lastSent[issue.id].map { now.timeIntervalSince($0) >= 6 * 3600 } ?? true }
    }
}
