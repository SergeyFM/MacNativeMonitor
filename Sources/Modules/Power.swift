import Foundation
import Shim

// Power rails from the IOReport "Energy Model" group: per-rail mJ/uJ/nJ
// energy counters, delta'd over the sampling interval → watts.
//
// Bucketing rules ported from vladkens/macmon's IOReport branch
// (refs/macmon_metrics.rs):
//   "GPU Energy"                        → gpu
//   * ends with "CPU Energy"            → cpu   (Basic/Max chips)
//   * DIE_<d>_EACC_CPU / DIE_<d>_PACC<k>_CPU → cpu (Ultra cluster aggregates)
//   * ANE*                              → ane
//   * DRAM*                             → ram
//   * DCS*                              → dcs
//   * "GPU SRAM"*                       → gpuSram
// Units per macmon's cfio_watts: mJ/uJ/nJ/J counters scaled by dt.
struct PowerSample {
    var chipWatts: Double?
    var cpuWatts: Double?
    var gpuWatts: Double?
    var aneWatts: Double?
    var ramWatts: Double?
    var dcsWatts: Double?
    var gpuSramWatts: Double?
    var channelCount: Int = 0
    /// v0.5: wall/adapter input power (SMC PDTR) — total system draw
    /// including conversion losses. nil when the key is unreadable.
    var dcInWatts: Double?
}

final class PowerSampler {
    private let store: SettingsStore
    private var sub: UnsafeMutableRawPointer?       // +1, MRRelease on deinit
    private var subbed: UnsafeMutableRawPointer?    // +1 subscribed-channel dict
    private var prevSample: UnsafeMutableRawPointer?
    private var prevTime: CFTimeInterval = 0

    init(store: SettingsStore = .shared) {
        self.store = store
        var out: UnsafeMutableRawPointer?
        sub = MRSubscribeGroup("Energy Model", nil, &out)
        subbed = out
    }

    deinit {
        MRRelease(prevSample)
        MRRelease(subbed)
        MRRelease(sub)
    }

    /// Call once per tick. The first two calls establish the baseline and
    /// return nil; afterwards each call yields the watts over the interval.
    func sample() -> PowerSample? {
        guard let sub, let subbed else { return nil }
        guard let sNew = MRCreateSamples(sub, subbed) else { return nil }
        let now = CFAbsoluteTimeGetCurrent()

        guard let prev = prevSample else {
            prevSample = sNew
            prevTime = now
            return nil
        }
        let dt = now - prevTime
        // Compute the delta while both samples are still alive, then rotate.
        let delta = MRCreateSamplesDelta(prev, sNew)
        MRRelease(prev)
        prevSample = sNew
        prevTime = now
        guard let delta, dt > 0.05 else { return nil }
        defer { MRRelease(delta) }

        let arr = MRAccessDeltaChannels(delta)
        let n = MRAccessArrayCount(arr)
        guard n > 0 else { return nil }

        var cpu = 0.0, gpu = 0.0, ane = 0.0, ram = 0.0, dcs = 0.0, gpuSram = 0.0
        var hasCPU = false, hasGPU = false, hasANE = false, hasRAM = false, hasDCS = false, hasSram = false
        let cfg = store.settings.sensors

        for i in 0..<n {
            guard let item = MRAccessArrayItem(arr, i) else { continue }
            let name = cString(MRChannelName(item))
            let unit = cString(MRChannelUnit(item))
            let scale: Double
            switch unit {
            case "mJ": scale = 1e3
            case "uJ": scale = 1e6
            case "nJ": scale = 1e9
            case "J":  scale = 1
            default: continue
            }
            let v = Double(MRSimpleValue(item, 0))
            let w = v / scale / dt

            if !cfg.powerGPUChannelName.isEmpty, name == cfg.powerGPUChannelName {
                gpu += w; hasGPU = true
            } else if (!cfg.powerCPUSuffix.isEmpty && name.hasSuffix(cfg.powerCPUSuffix)) ||
                      isUltraClusterCPU(name, cfg.powerCPUClusterPrefixes) {
                cpu += w; hasCPU = true
            } else if !cfg.powerANEPrefix.isEmpty, name.hasPrefix(cfg.powerANEPrefix) {
                ane += w; hasANE = true
            } else if !cfg.powerRAMPrefix.isEmpty, name.hasPrefix(cfg.powerRAMPrefix) {
                ram += w; hasRAM = true
            } else if !cfg.powerDCSPrefix.isEmpty, name.hasPrefix(cfg.powerDCSPrefix) {
                dcs += w; hasDCS = true
            } else if !cfg.powerGPUSRAMPrefix.isEmpty, name.hasPrefix(cfg.powerGPUSRAMPrefix) {
                gpuSram += w; hasSram = true
            }
        }

        var rs = PowerSample(channelCount: Int(n))
        if hasCPU { rs.cpuWatts = cpu }
        if hasGPU { rs.gpuWatts = gpu }
        if hasANE { rs.aneWatts = ane }
        if hasRAM { rs.ramWatts = ram }
        if hasDCS { rs.dcsWatts = dcs }
        if hasSram { rs.gpuSramWatts = gpuSram }
        // chip total = sum of rails (macmon: with_power_totals completes chip)
        let total = (rs.cpuWatts ?? 0) + (rs.gpuWatts ?? 0) + (rs.aneWatts ?? 0) +
                    (rs.ramWatts ?? 0) + (rs.dcsWatts ?? 0) + (rs.gpuSramWatts ?? 0)
        if hasCPU || hasGPU { rs.chipWatts = total }
        // v0.5: wall/adapter input power via SMC (PDTR on Apple Silicon —
        // macmon's get_smc_power recipe). Not an Energy Model rail: it is
        // the total system draw including conversion losses. A bare >0.5 W
        // floor hides degenerate zero reads instead of showing "Wall 0.0 W".
        if let smc = SMCReader(), let w = smc.readFlt(cfg.powerWallSMCKey),
           w.isFinite, w > 0.5 {
            rs.dcInWatts = w
        }
        return rs
    }

    /// "DIE_<d>_EACC_CPU" / "DIE_<d>_PACC<k>_CPU" — per-die CPU cluster
    /// aggregate counters on Ultra chips (no trailing core digit, no suffix).
    /// Cluster prefixes are configurable for other Mac models.
    private func isUltraClusterCPU(_ name: String, _ clusterPrefixes: [String]) -> Bool {
        let parts = name.split(separator: "_").map(String.init)
        guard parts.count == 4, parts[0] == "DIE", Int(parts[1]) != nil else { return false }
        let cluster = parts[2]
        let ok = clusterPrefixes.contains { !$0.isEmpty && cluster.hasPrefix($0) }
        guard ok else { return false }
        return parts[3] == "CPU"
    }

    private func cString(_ p: UnsafeMutableRawPointer?) -> String {
        guard let p else { return "" }
        var buf = [CChar](repeating: 0, count: 256)
        let ok = buf.withUnsafeMutableBufferPointer { MRCStringCopy(p, $0.baseAddress!, 256) }
        return ok == 1 ? String(cString: &buf) : ""
    }
}
