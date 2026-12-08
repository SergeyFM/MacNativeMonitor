import Foundation
import Shim

// GPU system-memory footprint from AGXAccelerator's "PerformanceStatistics"
// ("Alloc system memory" / "In use system memory" — the same values nvtop
// shows; macmon's gpu_memory() recipe).
struct GpuSample {
    let allocBytes: UInt64
    let inUseBytes: UInt64
}

final class GpuSampler {
    private let store: SettingsStore
    init(store: SettingsStore = .shared) { self.store = store }

    func sample() -> GpuSample? {
        let cfg = store.settings.sensors
        var alloc: UInt64 = 0
        var used: UInt64 = 0
        let ok = cfg.gpuMemAllocKey.withCString { a -> Int32 in
            cfg.gpuMemInUseKey.withCString { u -> Int32 in
                MRGPUBytes(&alloc, &used, a, u)
            }
        }
        guard ok == 1 else { return nil }
        return GpuSample(allocBytes: alloc, inUseBytes: used)
    }
}
