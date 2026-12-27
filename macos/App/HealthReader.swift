import Darwin
import Foundation

/// The Mac's room and load for its state (spec 001 FR-065b).
enum HealthReader {
    static func read() -> Health {
        let memory = memory()
        return Health(
            disks: disk(at: "/").map { [$0] }, memoryFreeBytes: memory?.free, memoryTotalBytes: memory?.total,
            load: load(), cpus: ProcessInfo.processInfo.activeProcessorCount)
    }

    /// The startup disk: its volumes share one room, and unlike a network home folder it always
    /// answers at once.
    static func disk(at path: String) -> Health.Disk? {
        var fs = statfs()
        guard statfs(path, &fs) == 0, fs.f_blocks > 0 else { return nil }
        let block = Int64(fs.f_bsize)
        return Health.Disk(
            path: path, freeBytes: Int64(clamping: fs.f_bavail) * block,
            totalBytes: Int64(clamping: fs.f_blocks) * block)
    }

    /// What programs can still get: all but what Activity Monitor calls Memory Used (app memory,
    /// wired and compressed).
    static func memory() -> (free: Int64, total: Int64)? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let total = Int64(clamping: ProcessInfo.processInfo.physicalMemory)
        let pages =
            Int64(stats.internal_page_count) - Int64(stats.purgeable_count) + Int64(stats.wire_count)
            + Int64(stats.compressor_page_count)
        return (min(max(total - pages * Int64(sysconf(_SC_PAGESIZE)), 0), total), total)
    }

    static func load() -> Double? {
        var loads = [Double](repeating: 0, count: 1)
        return getloadavg(&loads, 1) == 1 ? (loads[0] * 100).rounded() / 100 : nil
    }
}
