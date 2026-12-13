import Foundation
import Darwin

// RAM usage via host_statistics64(HOST_VM_INFO64), using macmon's libc_ram()
// formula: active + inactive + wired + speculative + compressed pages,
// minus purgeable and external pages, times the page size.
struct MemorySample {
    let usedBytes: UInt64
    let totalBytes: UInt64
    let wiredBytes: UInt64
    let compressedBytes: UInt64
    let swapUsedBytes: UInt64
    let swapTotalBytes: UInt64
    /// kern.memorystatus_level (0...100; higher = more headroom). nil = unreadable.
    /// v0.11 note: weak pressure gauge (XNU counts active pages as available,
    /// ±5 hysteresis) — fine as "available %", NOT as the pressure state.
    let statusLevel: UInt32?
    /// v0.11: kern.memorystatus_vm_pressure_level — 1 = NORMAL, 2 = WARN,
    /// 4 = CRITICAL; the exact signal behind Activity Monitor's green/yellow/red.
    let pressureLevel: UInt32?

    var usedPct: Double {
        totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) * 100 : 0
    }
}

final class MemorySampler {
    func sample() -> MemorySample? {
        // v0.15: pass the KERNEL's HOST_VM_INFO64_COUNT (62 on macOS 26),
        // not the SDK struct stride (104 integer_t). Passing the larger
        // stride made the kernel log "host_statistics64() count is larger
        // than expected (actual:104 > HOST_VM_INFO64_COUNT:62)" every tick
        // — an E-level message that fed the v0.15 System Errors widget with
        // its own bug. All fields read below live in the first 62.
        var count = mach_msg_type_number_t(62)
        var stats = vm_statistics64()
        let rc = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard rc == KERN_SUCCESS else { return nil }

        let pageSize = UInt64(sysconf(_SC_PAGESIZE))
        // vm_statistics64 counters arrive as integer_t/natural_t depending on
        // SDK; accept any integer width.
        func pages<T: BinaryInteger>(_ n: T) -> UInt64 {
            UInt64(max(0, Int64(n))) * pageSize
        }

        let used = pages(stats.active_count) &+ pages(stats.inactive_count)
            &+ pages(stats.wire_count) &+ pages(stats.speculative_count)
            &+ pages(stats.compressor_page_count)
            &- pages(stats.purgeable_count) &- pages(stats.external_page_count)

        let total = SystemInfo.totalMemory
        let (swapUsed, swapTotal) = Self.swapUsage()
        return MemorySample(usedBytes: used, totalBytes: total,
                            wiredBytes: pages(stats.wire_count),
                            compressedBytes: pages(stats.compressor_page_count),
                            swapUsedBytes: swapUsed, swapTotalBytes: swapTotal,
                            statusLevel: SystemInfo.sysctlU32("kern.memorystatus_level"),
                            pressureLevel: SystemInfo.sysctlU32("kern.memorystatus_vm_pressure_level"))
    }

    /// vm.swapusage → (used, total). xsw_usage layout is verified against
    /// `sysctl vm.swapusage` output in --selftest; hides itself when the
    /// values look implausible (total > 64 GiB or used > total).
    private static func swapUsage() -> (UInt64, UInt64) {
        var buf = [UInt64](repeating: 0, count: 4)
        var size = MemoryLayout<UInt64>.size * 4
        // NB: must use withUnsafeMutableBufferPointer — withUnsafeMutablePointer(to: &array)
        // points at the Array struct itself, and sysctl would clobber its internals.
        let ok = buf.withUnsafeMutableBufferPointer { bp in
            sysctlbyname("vm.swapusage", bp.baseAddress, &size, nil, 0)
        }
        guard ok == 0 else { return (0, 0) }
        // xsw_usage layout verified empirically against `sysctl vm.swapusage`
        // (raw dump: total, free, used — e.g. [10737418240, 1804271616, 8933146624]).
        let total = buf[0]
        let used = buf[2]
        guard total > 0, total < 64 << 30, used <= total else { return (0, 0) }
        return (used, total)
    }
}
