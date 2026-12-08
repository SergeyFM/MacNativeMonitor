import Foundation
import Darwin

// Per-core CPU utilization from host_processor_info(PROCESSOR_CPU_LOAD_INFO).
// The info array is `coreCount` chunks of 4 UInt32 ticks (user, system,
// idle, nice); utilization is the delta between two samples. Same approach as
// vladkens/macmon's cpu_load_ticks() and exelban/stats.
struct CPUTimeSample {
    let totalPct: Double        // 0...100 across all cores
    let corePct: [Double]       // 0...100 per core, core 0 first
    let coreCount: Int
}

final class CPUTimeSampler {
    private var prevTicks: [UInt32]?  // 4 ticks per core, concatenated

    private struct Ticks {
        var user: UInt32
        var system: UInt32
        var idle: UInt32
        var nice: UInt32
        var busy: UInt32 { user &+ system &+ nice }
        var total: UInt32 { busy &+ idle }
    }

    func sample() -> CPUTimeSample? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let rc = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO,
                                     &count, &info, &infoCount)
        guard rc == KERN_SUCCESS, let info, count > 0 else { return nil }
        defer {
            vm_deallocate(mach_task_self_,
                          vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(UInt(infoCount) * UInt(MemoryLayout<integer_t>.stride)))
        }

        let n = Int(count)
        guard infoCount >= mach_msg_type_number_t(n * 4) else { return nil }
        let raw = UnsafeBufferPointer<UInt32>(start: UnsafePointer<UInt32>(bitPattern: UInt(bitPattern: info))!,
                                              count: n * 4)
        var cur = [Ticks]()
        cur.reserveCapacity(n)
        for i in 0..<n {
            let t = Ticks(user: raw[i * 4], system: raw[i * 4 + 1],
                          idle: raw[i * 4 + 2], nice: raw[i * 4 + 3])
            cur.append(t)
        }
        defer { prevTicks = rawArray(cur) }

        guard let prev = prevTicks, prev.count == cur.count * 4 else {
            // First sample after launch: no deltas yet. Report zeros rather
            // than nothing so the UI has a stable shape.
            return CPUTimeSample(totalPct: 0, corePct: Array(repeating: 0, count: n), coreCount: n)
        }

        var corePct = [Double](repeating: 0, count: n)
        var totalBusyDelta: Double = 0
        var totalDelta: Double = 0
        for i in 0..<n {
            let p = Ticks(user: prev[i * 4], system: prev[i * 4 + 1],
                          idle: prev[i * 4 + 2], nice: prev[i * 4 + 3])
            let c = cur[i]
            let busyD = Double(c.busy &- p.busy)
            let totalD = Double(c.total &- p.total)
            totalBusyDelta += busyD
            totalDelta += totalD
            if totalD > 0 {
                corePct[i] = min(100, max(0, busyD / totalD * 100))
            }
        }
        let total = totalDelta > 0 ? min(100, max(0, totalBusyDelta / totalDelta * 100)) : 0
        return CPUTimeSample(totalPct: total, corePct: corePct, coreCount: n)
    }

    private func rawArray(_ ticks: [Ticks]) -> [UInt32] {
        var out = [UInt32]()
        out.reserveCapacity(ticks.count * 4)
        for t in ticks {
            out.append(t.user); out.append(t.system); out.append(t.idle); out.append(t.nice)
        }
        return out
    }
}
