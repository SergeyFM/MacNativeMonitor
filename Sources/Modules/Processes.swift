import Foundation
import Darwin

// Per-process RSS + CPU utilization via libproc (proc_listpids /
// proc_pidinfo(PROC_PIDTASKINFO) / proc_name). Same calls as the validated
// probe; CPU% is derived from the delta of (user+system) nanoseconds.
struct ProcRow {
    let pid: Int32
    let name: String
    let rss: UInt64
    let cpuPct: Double
    let cpuSeconds: Double
}

struct ProcSample {
    var topCPU: [ProcRow] = []
    var topMemory: [ProcRow] = []
    var processCount: Int = 0
    var totalRSS: UInt64 = 0
}

final class ProcessSampler {
    // Mirrors struct proc_taskinfo (libproc). Layout validated against the
    // probe run: RSS and CPU-time fields come back sane for real processes.
    private struct ProcTaskInfo {
        var pti_virtual_size: UInt64 = 0
        var pti_resident_size: UInt64 = 0
        var pti_total_user: UInt64 = 0
        var pti_total_system: UInt64 = 0
        var pti_threads_user: UInt64 = 0
        var pti_threads_system: UInt64 = 0
        var pti_policy: Int32 = 0
        var pti_faults: Int32 = 0
        var pti_pageins: Int32 = 0
        var pti_cow_faults: Int32 = 0
        var pti_messages_sent: Int32 = 0
        var pti_messages_received: Int32 = 0
        var pti_syscalls_mach: Int32 = 0
        var pti_syscalls_unix: Int32 = 0
        var pti_csw: Int32 = 0
        var pti_threadnum: Int32 = 0
        var pti_numrunning: Int32 = 0
        var pti_priority: Int32 = 0
    }

    private var prev: [Int32: (cpuNs: UInt64, wall: TimeInterval)] = [:]

    // libproc.h macro not imported into Swift (same value as probe2).
    private static let procListPidsAll: UInt32 = 1

    func sample() -> ProcSample? {
        let now = Date().timeIntervalSince1970
        let count = proc_listpids(Self.procListPidsAll, 0, nil, 0)
        guard count > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(count))
        _ = proc_listpids(Self.procListPidsAll, 0, &pids,
                          Int32(MemoryLayout<pid_t>.size) * Int32(count))

        var rows: [ProcRow] = []
        rows.reserveCapacity(256)
        var newPrev: [Int32: (cpuNs: UInt64, wall: TimeInterval)] = [:]
        newPrev.reserveCapacity(rows.capacity)
        var totalRSS: UInt64 = 0

        for pid in pids where pid > 0 {
            var ti = ProcTaskInfo()
            let r = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti,
                                 Int32(MemoryLayout<ProcTaskInfo>.size))
            guard r == Int32(MemoryLayout<ProcTaskInfo>.size) else { continue }
            var nameBuf = [CChar](repeating: 0, count: 64)
            _ = proc_name(pid, &nameBuf, 64)
            let name = String(cString: &nameBuf)
            let cpuNs = ti.pti_total_user &+ ti.pti_total_system

            var pct = 0.0
            if let p = prev[pid] {
                let dt = now - p.wall
                if dt > 0.05, cpuNs >= p.cpuNs {
                    pct = min(100 * Double(SystemInfo.physicalCores > 0 ? SystemInfo.physicalCores : 1),
                              Double(cpuNs - p.cpuNs) / dt / 1e9 * 100)
                }
            }
            newPrev[pid] = (cpuNs, now)
            totalRSS += ti.pti_resident_size
            rows.append(ProcRow(pid: pid, name: name, rss: ti.pti_resident_size,
                                cpuPct: pct, cpuSeconds: Double(cpuNs) / 1e9))
        }
        prev = newPrev

        var rs = ProcSample()
        rs.processCount = rows.count
        rs.totalRSS = totalRSS
        rs.topCPU = Array(rows.filter { $0.cpuPct > 0.05 }.sorted { $0.cpuPct > $1.cpuPct }.prefix(8))
        rs.topMemory = Array(rows.sorted { $0.rss > $1.rss }.prefix(8))
        return rs
    }
}
