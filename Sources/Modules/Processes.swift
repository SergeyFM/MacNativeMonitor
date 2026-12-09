import Foundation
import Darwin

// Per-process RSS + CPU utilization via libproc (proc_listpids /
// proc_pidinfo(PROC_PIDTASKINFO) / proc_name). Same calls as the validated
// probe; CPU% is derived from the delta of (user+system) nanoseconds.
//
// v0.4 (user request): the list republishes at most once per 5 s and each
// value is the average utilization over the previous 10 s, so the display
// stops flickering between instantaneous spikes. The full table scan is
// rate-limited to 1 Hz — a 10 s average does not need faster sampling, and
// at the 0.2 s refresh interval that would mean ~2500 proc_pidinfo calls/s.
struct ProcRow {
    let pid: Int32
    let name: String
    let rss: UInt64
    var cpuPct: Double   // set by buildSample() from the pid's ring average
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

    /// One (wall, cpuNanoseconds) observation of a process.
    private struct CPUPoint {
        let t: TimeInterval
        let cpuNs: UInt64
    }

    static let scanInterval: TimeInterval = 1.0      // full-table scan rate limit
    static let publishInterval: TimeInterval = 5.0   // list refresh period (user spec)
    static let averageWindow: TimeInterval = 10.0    // averaging window (user spec)

    /// Per-pid CPU ring, trimmed to `averageWindow` + 1 s margin.
    private var rings: [Int32: [CPUPoint]] = [:]
    /// Latest raw scan (names/RSS/CPU totals) — republished between scans.
    private var lastScan: [ProcRow] = []
    private var lastScanTotalRSS: UInt64 = 0
    private var lastPublish: ProcSample?
    private var lastScanAt: TimeInterval = 0
    private var lastPublishAt: TimeInterval = 0

    // libproc.h macro not imported into Swift (same value as probe2).
    private static let procListPidsAll: UInt32 = 1

    /// `force` bypasses the 5 s publish cadence (used by --selftest to
    /// verify the averaging path end to end).
    func sample(force: Bool = false) -> ProcSample? {
        let now = Date().timeIntervalSince1970
        if now - lastScanAt >= Self.scanInterval || lastPublish == nil {
            scan(now: now)
            lastScanAt = now
        }
        if force || lastPublish == nil || now - lastPublishAt >= Self.publishInterval {
            lastPublishAt = now
            lastPublish = buildSample()
        }
        return lastPublish
    }

    // MARK: scanning

    private func scan(now: TimeInterval) {
        let count = proc_listpids(Self.procListPidsAll, 0, nil, 0)
        guard count > 0 else { return }
        var pids = [pid_t](repeating: 0, count: Int(count))
        _ = proc_listpids(Self.procListPidsAll, 0, &pids,
                          Int32(MemoryLayout<pid_t>.size) * Int32(count))

        var rows: [ProcRow] = []
        rows.reserveCapacity(256)
        var seen = Set<Int32>()
        seen.reserveCapacity(256)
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

            // Append to the pid's ring; detect pid reuse (cpuNs going
            // backwards means a new process took the pid) and restart it.
            seen.insert(pid)
            if var ring = rings[pid], let last = ring.last, cpuNs < last.cpuNs {
                ring.removeAll()
            }
            rings[pid, default: []].append(CPUPoint(t: now, cpuNs: cpuNs))
            let cutoff = now - (Self.averageWindow + 1.0)
            if var ring = rings[pid] {
                while let first = ring.first, first.t < cutoff { ring.removeFirst() }
                rings[pid] = ring
            }

            totalRSS += ti.pti_resident_size
            rows.append(ProcRow(pid: pid, name: name, rss: ti.pti_resident_size,
                                cpuPct: 0, cpuSeconds: Double(cpuNs) / 1e9))
        }

        // Drop rings of pids that exited (keeps the dict from growing).
        if !seen.isEmpty { rings = rings.filter { seen.contains($0.key) } }
        lastScan = rows
        lastScanTotalRSS = totalRSS
    }

    // MARK: publishing

    /// Average CPU% of each pid over its ring window (≤ 10 s), then pick
    /// the top lists. Percentage semantics are unchanged from v0.3: 100 =
    /// one fully busy core, capped at 100 × physical cores.
    private func buildSample() -> ProcSample? {
        guard !lastScan.isEmpty else { return nil }
        let coreCap = 100 * Double(SystemInfo.physicalCores > 0 ? SystemInfo.physicalCores : 1)
        var rows = lastScan
        for i in rows.indices {
            guard let ring = rings[rows[i].pid], ring.count >= 2,
                  let first = ring.first, let last = ring.last else { continue }
            let dt = last.t - first.t
            guard dt >= 0.5, last.cpuNs >= first.cpuNs else { continue }
            let pct = Double(last.cpuNs - first.cpuNs) / dt / 1e9 * 100
            rows[i].cpuPct = min(coreCap, pct)
        }
        var rs = ProcSample()
        rs.processCount = rows.count
        rs.totalRSS = lastScanTotalRSS
        rs.topCPU = Array(rows.filter { $0.cpuPct > 0.05 }.sorted { $0.cpuPct > $1.cpuPct }.prefix(8))
        rs.topMemory = Array(rows.sorted { $0.rss > $1.rss }.prefix(8))
        return rs
    }
}