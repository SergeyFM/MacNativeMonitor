import Foundation
import Shim

// GPU readings from AGXAccelerator's "PerformanceStatistics":
//  - memory footprint ("Alloc system memory" / "In use system memory" — the
//    same values nvtop shows; macmon's gpu_memory() recipe)
//  - busy percentage ("Device Utilization %", v0.3; key is configurable in
//    case another GPU driver names it differently)
struct GpuSample {
    let allocBytes: UInt64
    let inUseBytes: UInt64
    let utilPct: Double?
}

final class GpuSampler {
    private let store: SettingsStore
    init(store: SettingsStore = .shared) { self.store = store }

    func sample() -> GpuSample? {
        let cfg = store.settings.sensors
        var alloc: UInt64 = 0
        var used: UInt64 = 0
        var util: UInt64 = 0
        var utilSeen: Int32 = 0
        let utilKey = cfg.gpuUtilKey ?? "Device Utilization %"
        let ok = cfg.gpuMemAllocKey.withCString { a -> Int32 in
            cfg.gpuMemInUseKey.withCString { u -> Int32 in
                utilKey.withCString { k -> Int32 in
                    MRGPUBytes(&alloc, &used, a, u, k, &util, &utilSeen)
                }
            }
        }
        guard ok == 1 else { return nil }
        return GpuSample(allocBytes: alloc, inUseBytes: used,
                         utilPct: utilSeen == 1 ? Double(util) : nil)
    }
}