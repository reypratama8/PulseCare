import Foundation
import Darwin

public struct ResourceSample: Codable, Sendable {
    public let residentBytes: UInt64
    public let peakResidentBytes: Int64
    public let physicalFootprintBytes: UInt64
    public let cpuSeconds: Double
    public static func capture() -> ResourceSample {
        var info = mach_task_basic_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        var vm = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let vmResult = withUnsafeMutablePointer(to: &vm) { ptr in ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount) } }
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
        return ResourceSample(residentBytes: result == KERN_SUCCESS ? info.resident_size : 0, peakResidentBytes: Int64(usage.ru_maxrss), physicalFootprintBytes: vmResult == KERN_SUCCESS ? vm.phys_footprint : 0, cpuSeconds: user + system)
    }
}
public struct IdleMeasurement: Codable, Sendable {
    public let duration: Double
    public let start: ResourceSample
    public let end: ResourceSample
    public let percentOfOneCPU: Double
    public static func measure(seconds: Double = 5) async -> IdleMeasurement {
        let date = Date(), sample = ResourceSample.capture()
        try? await Task.sleep(nanoseconds: UInt64(max(0.01, seconds) * 1_000_000_000))
        let elapsed = Date().timeIntervalSince(date), end = ResourceSample.capture()
        return IdleMeasurement(duration: elapsed, start: sample, end: end, percentOfOneCPU: max(0, (end.cpuSeconds - sample.cpuSeconds) / elapsed * 100))
    }
}
