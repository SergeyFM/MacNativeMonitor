import Foundation
import IOKit
import Shim

// MARK: - v0.12: P/E cluster + GPU frequencies
//
// Per-core frequencies from the IOReport "CPU Stats | CPU Core Performance
// States" residency channels × the DVFS tables stored on the AppleARMIODevice
// pmgr node (port of macmon's get_dvfs_mhz + calc_freq_from_residencies):
//   - each per-core channel's states are IDLE + one entry per DVFS table;
//     the frequency is the residency-weighted average over the FIRST
//     freqs.count active states (a fully idle core reads 0);
//   - cluster frequency = arithmetic mean of the per-core frequencies (idle
//     cores count 0), floored at the table's minimum frequency (macmon
//     aggregate_frequency — the cluster never reads below its idle floor);
//   - GPU frequency: the "GPU Performance States" channel (GPUPH) × the GPU
//     DVFS table, same algorithm.
//
// Host-core ↔ cluster mapping (the P/E grouping of the per-core bars):
// host_processor_info's core order is chip-specific (M2 Ultra: E 0-3, P 4-11,
// E 12-15, P 16-23 — interleaved per die). The IOReport per-core channels
// come in registration order matching it, so sorting the channels by
// (die, E-before-M-before-P, cluster, core) and pairing them with host cores
// 0...n-1 reproduces the mapping (verified on M2 Ultra with taskpolicy load
// tests: 8× background yes → hosts 0-3/12-15, 16× foreground → hosts 4-11/16-23).

/// CPU cluster kind — IOReport channel prefixes PCPU/ECPU/MCPU map to these;
/// the raw values double as the within-die ordering rank for the host-core
/// mapping (E blocks come before P blocks; an M tier would sit between).
enum CoreCluster: UInt8 {
    case e = 0
    case m = 1
    case p = 2
}

struct FrequencySample {
    /// Cluster frequencies in MHz (per-core mean, floored at the table min);
    /// nil when the cluster has no channels or no DVFS table.
    var pMHz: Double?
    var eMHz: Double?
    var mMHz: Double?
    var gpuMHz: Double?
    var pCoreCount = 0
    var eCoreCount = 0
    var mCoreCount = 0
    /// Highest frequency of each table — the CPU widget uses them as the
    /// shared absolute scale of the frequency chart.
    var pMaxMHz = 0.0
    var eMaxMHz = 0.0
    var gpuMaxMHz = 0.0
    /// Cluster of every host core, in host_processor_info index order.
    var coreClusters: [CoreCluster] = []
}

// MARK: - helper (CFStringRef from the IOReport getters; same pattern as
// Power.swift / Bandwidth.swift — MRChannelName & friends return CFStringRef)

private func cString(_ p: UnsafeMutableRawPointer?) -> String {
    guard let p else { return "" }
    var buf = [CChar](repeating: 0, count: 256)
    let ok = buf.withUnsafeMutableBufferPointer { MRCStringCopy(p, $0.baseAddress!, 256) }
    return ok == 1 ? String(cString: &buf) : ""
}

final class FrequencySampler {
    private let store: SettingsStore

    // Two IOReport subscriptions: per-core CPU residency + GPU residency.
    private var cpuSub: UnsafeMutableRawPointer?
    private var cpuSubbed: UnsafeMutableRawPointer?
    private var gpuSub: UnsafeMutableRawPointer?
    private var gpuSubbed: UnsafeMutableRawPointer?
    private var prevCpuSample: UnsafeMutableRawPointer?
    private var prevGpuSample: UnsafeMutableRawPointer?
    private var prevTime: CFTimeInterval = 0

    // DVFS tables in MHz (registry order; ascending on M1–M3).
    private var pFreqs: [Double] = []
    private var eFreqs: [Double] = []
    private var mFreqs: [Double] = []
    private var gpuFreqs: [Double] = []

    /// Host core → cluster, in host_processor_info index order.
    private let channelClusters: [CoreCluster]

    init(store: SettingsStore = .shared) {
        self.store = store
        // Static helpers first — `channelClusters` must be initialized before
        // any instance method (two-phase init).
        channelClusters = Self.hostClusterOrder()
        var out: UnsafeMutableRawPointer?
        cpuSub = MRSubscribeGroup("CPU Stats", "CPU Core Performance States", &out)
        cpuSubbed = out
        var gout: UnsafeMutableRawPointer?
        gpuSub = MRSubscribeGroup("GPU Stats", "GPU Performance States", &gout)
        gpuSubbed = gout
        loadTables()
    }

    deinit {
        MRRelease(prevCpuSample)
        MRRelease(prevGpuSample)
        MRRelease(cpuSubbed)
        MRRelease(gpuSubbed)
        MRRelease(cpuSub)
        MRRelease(gpuSub)
    }

    // MARK: - sampling

    /// Call once per tick. The first two calls establish the baseline and
    /// return nil; afterwards each call yields the interval's frequencies.
    func sample() -> FrequencySample? {
        guard let cpuSub, let cpuSubbed, let gpuSub, let gpuSubbed else { return nil }
        guard let cNew = MRCreateSamples(cpuSub, cpuSubbed),
              let gNew = MRCreateSamples(gpuSub, gpuSubbed) else { return nil }
        let now = CFAbsoluteTimeGetCurrent()
        guard let pc = prevCpuSample, let pg = prevGpuSample else {
            prevCpuSample = cNew
            prevGpuSample = gNew
            prevTime = now
            return nil
        }
        let dt = now - prevTime
        // Compute the deltas while both samples are alive, then rotate.
        let cDelta = MRCreateSamplesDelta(pc, cNew)
        let gDelta = MRCreateSamplesDelta(pg, gNew)
        MRRelease(pc)
        MRRelease(pg)
        prevCpuSample = cNew
        prevGpuSample = gNew
        prevTime = now
        guard let cDelta, let gDelta, dt > 0.05 else {
            MRRelease(cDelta)
            MRRelease(gDelta)
            return nil
        }
        defer {
            MRRelease(cDelta)
            MRRelease(gDelta)
        }

        var out = FrequencySample()
        out.pMaxMHz = pFreqs.max() ?? 0
        out.eMaxMHz = eFreqs.max() ?? 0
        out.gpuMaxMHz = gpuFreqs.max() ?? 0

        // Per-core CPU channels → cluster means (macmon aggregate_frequency).
        var pSum = 0.0, pN = 0
        var eSum = 0.0, eN = 0
        var mSum = 0.0, mN = 0
        let carr = MRAccessDeltaChannels(cDelta)
        let cn = MRAccessArrayCount(carr)
        for i in 0..<cn {
            guard let item = MRAccessArrayItem(carr, i) else { continue }
            let name = cString(MRChannelName(item))
            guard let kind = Self.coreKind(name) else { continue }
            let table: [Double]
            switch kind {
            case .p: table = pFreqs
            case .e: table = eFreqs
            case .m: table = mFreqs
            }
            let states = Self.states(of: item)
            guard Self.freqsFit(states, table) else { continue }
            let mhz = Self.calcFreq(states, table)
            switch kind {
            case .p: pSum += mhz; pN += 1
            case .e: eSum += mhz; eN += 1
            case .m: mSum += mhz; mN += 1
            }
        }
        out.pCoreCount = pN
        out.eCoreCount = eN
        out.mCoreCount = mN
        if pN > 0, let floor = pFreqs.first { out.pMHz = max(pSum / Double(pN), floor) }
        if eN > 0, let floor = eFreqs.first { out.eMHz = max(eSum / Double(eN), floor) }
        if mN > 0, let floor = mFreqs.first { out.mMHz = max(mSum / Double(mN), floor) }

        // GPU frequency: first channel of the subgroup (GPUPH).
        let garr = MRAccessDeltaChannels(gDelta)
        let gn = MRAccessArrayCount(garr)
        for i in 0..<gn {
            guard let item = MRAccessArrayItem(garr, i) else { continue }
            let states = Self.states(of: item)
            guard Self.freqsFit(states, gpuFreqs) else { continue }
            out.gpuMHz = Self.calcFreq(states, gpuFreqs)
            break
        }

        out.coreClusters = channelClusters
        return out
    }

    // MARK: - channel parsing (macmon parse_cpu_core_channel / sort keys)

    /// Cluster kind from a "DIE_<d>_<PCPU|ECPU|MCPU><k>_CPU<n>" name;
    /// macmon's priority order (PCPU, MCPU, ECPU).
    private static func coreKind(_ name: String) -> CoreCluster? {
        if name.contains("PCPU") { return .p }
        if name.contains("MCPU") { return .m }
        if name.contains("ECPU") { return .e }
        return nil
    }

    private struct ChannelKey {
        var die = 0
        var rank = 0      // cluster rank within a die (E < M < P)
        var cluster = 0   // PCPU=0, PCPU1=1… (Ultra chips run two P clusters)
        var core = 0
    }

    /// (die, cluster rank, cluster, core) — macmon's cpu_core_sort_key plus
    /// the E-before-P rank that reproduces host_processor_info's order on
    /// Ultra chips (macmon's own tie order is HashMap-arbitrary; the host
    /// mapping needs it deterministic).
    private static func sortKey(ofChannel name: String) -> ChannelKey? {
        guard let kind = coreKind(name) else { return nil }
        var key = ChannelKey()
        key.rank = Int(kind.rawValue)
        if name.hasPrefix("DIE_") {
            let rest = name.dropFirst(4)
            if let id = rest.split(separator: "_").first, let d = Int(id) { key.die = d }
        }
        for prefix in ["PCPU", "ECPU", "MCPU"] {
            guard let r = name.range(of: prefix) else { continue }
            let suffix = String(name[r.upperBound...])
            if let u = suffix.range(of: "_CPU") {
                let clusterStr = String(suffix[..<u.lowerBound])
                let coreStr = String(suffix[u.upperBound...])
                key.cluster = Int(clusterStr) ?? 0
                key.core = Int(coreStr) ?? 0
            } else {
                // No "_CPU" tail: digits directly after the prefix.
                let digits = suffix.prefix(while: { $0.isNumber })
                key.core = Int(digits) ?? 0
            }
            return key
        }
        return nil
    }

    /// Host-core → cluster order: every per-core channel, sorted by
    /// (die, E-before-M-before-P, cluster, core) — the registration order
    /// host_processor_info matches (verified on M2 Ultra).
    private static func hostClusterOrder() -> [CoreCluster] {
        guard let arr = MRCopyAllChannelsArray() else { return [] }
        defer { MRRelease(arr) }
        let n = MRAccessArrayCount(arr)
        var chans: [(key: ChannelKey, kind: CoreCluster)] = []
        for i in 0..<n {
            guard let item = MRAccessArrayItem(arr, i) else { continue }
            guard cString(MRChannelSubGroup(item)) == "CPU Core Performance States" else { continue }
            let name = cString(MRChannelName(item))
            guard let kind = coreKind(name), let key = sortKey(ofChannel: name) else { continue }
            chans.append((key, kind))
        }
        chans.sort { a, b in
            (a.key.die, a.key.rank, a.key.cluster, a.key.core)
                < (b.key.die, b.key.rank, b.key.cluster, b.key.core)
        }
        return chans.map { $0.kind }
    }

    // MARK: - residency → frequency (macmon calc_freq_from_residencies)

    /// State residencies of a delta channel: [(state name, residency)].
    private static func states(of item: UnsafeMutableRawPointer) -> [(String, Double)] {
        let st = MRStateCount(item)
        guard st > 0 else { return [] }
        var out: [(String, Double)] = []
        out.reserveCapacity(Int(st))
        for k in Int32(0)..<st {
            out.append((cString(MRStateName(item, k)), Double(MRStateResidency(item, k))))
        }
        return out
    }

    /// macmon freqs_fit: a frequency for each state after the leading
    /// IDLE/DOWN/OFF (and more states than frequencies, so the idle state
    /// never consumes a frequency entry).
    private static func freqsFit(_ states: [(String, Double)], _ freqs: [Double]) -> Bool {
        guard !freqs.isEmpty else { return false }
        let active = states.drop(while: {
            $0.0 == "IDLE" || $0.0 == "DOWN" || $0.0 == "OFF"
        }).count
        return states.count > freqs.count && active >= freqs.count
    }

    /// Residency-weighted average over the FIRST freqs.count active states
    /// (leading IDLE/DOWN/OFF skipped); 0 when the core never left idle.
    private static func calcFreq(_ states: [(String, Double)], _ freqs: [Double]) -> Double {
        guard let offset = states.firstIndex(where: {
            $0.0 != "IDLE" && $0.0 != "DOWN" && $0.0 != "OFF"
        }) else { return 0 }
        var usage = 0.0
        for i in 0..<freqs.count { usage += states[offset + i].1 }
        guard usage > 0 else { return 0 }
        var avg = 0.0
        for i in 0..<freqs.count {
            avg += (states[offset + i].1 / usage) * freqs[i]
        }
        return avg
    }

    // MARK: - DVFS tables (macmon get_dvfs_mhz / cpu_freqs / acc-clusters)

    private func loadTables() {
        let cfg = store.settings.sensors
        // M1–M3 and A-series store frequencies in Hz, M4+ in kHz (macmon
        // cpu_freq_scale); the GPU table is always Hz (macmon gpu_scale).
        let chip = SystemInfo.chipName
        let hz = chip.contains("M1") || chip.contains("M2")
            || chip.contains("M3") || chip.contains("A1")
        let cpuScale: Double = hz ? 1e6 : 1e3
        let gpuScale: Double = 1e6

        // The tables live on the "pmgr" node (M1–M5) or a "pmgr-child" node
        // (M6+); take the first pmgr-family node that carries any tables.
        var props: [String: Any]?
        var iter: io_iterator_t = 0
        if IOServiceGetMatchingServices(0, IOServiceMatching("AppleARMIODevice")!, &iter) == KERN_SUCCESS {
            var svc = IOIteratorNext(iter)
            while svc != 0 {
                var nameBuf = [CChar](repeating: 0, count: 128)
                if IORegistryEntryGetName(svc, &nameBuf) == KERN_SUCCESS {
                    let name = String(cString: &nameBuf)
                    if name == "pmgr" || name == "pmgr-child" {
                        var cfProps: Unmanaged<CFMutableDictionary>?
                        if IORegistryEntryCreateCFProperties(svc, &cfProps, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                           let d = cfProps?.takeRetainedValue() as? [String: Any],
                           d.keys.contains(where: { $0.hasPrefix("voltage-states") }) || d["acc-clusters"] != nil {
                            props = d
                        }
                    }
                }
                IOObjectRelease(svc)
                svc = IOIteratorNext(iter)
            }
            IOObjectRelease(iter)
        }
        guard let props else { return }

        // acc-clusters discovery (M5+): 8-byte entries (voltage-states index,
        // cluster type); the highest type is the P table, the second-highest
        // the E/M table (macmon parse_acc_clusters).
        var accKeys: (second: String, last: String)?
        if let data = props["acc-clusters"] as? Data {
            let bytes = [UInt8](data)
            var clusters: [(type: UInt8, key: String)] = []
            var i = 0
            while i + 8 <= bytes.count {
                clusters.append((bytes[i + 1], "voltage-states\(bytes[i])-sram"))
                i += 8
            }
            clusters.sort { $0.type < $1.type }
            if clusters.count >= 2 {
                accKeys = (clusters[clusters.count - 2].key, clusters[clusters.count - 1].key)
            }
        }

        func table(_ key: String, scale: Double) -> [Double] {
            guard !key.isEmpty, let data = props[key] as? Data else { return [] }
            let bytes = [UInt8](data)
            var out: [Double] = []
            var j = 0
            while j + 8 <= bytes.count {
                // 8-byte pairs: frequency u32 LE at offset 0, voltage at 4.
                let freq = UInt32(bytes[j]) | UInt32(bytes[j + 1]) << 8
                    | UInt32(bytes[j + 2]) << 16 | UInt32(bytes[j + 3]) << 24
                out.append(Double(freq) / scale)
                j += 8
            }
            return out
        }

        pFreqs = table(cfg.freqPTableProperty, scale: cpuScale)
        if pFreqs.isEmpty, let k = accKeys?.last { pFreqs = table(k, scale: cpuScale) }
        eFreqs = table(cfg.freqETableProperty, scale: cpuScale)
        if eFreqs.isEmpty, let k = accKeys?.second { eFreqs = table(k, scale: cpuScale) }
        mFreqs = table(cfg.freqMTableProperty, scale: cpuScale)
        if mFreqs.isEmpty, let k = accKeys?.second { mFreqs = table(k, scale: cpuScale) }
        gpuFreqs = table(cfg.freqGPUTableProperty, scale: gpuScale)
    }
}