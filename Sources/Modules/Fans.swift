import Foundation

// Fan speeds via the AppleSMC user client (SMCReader): fan keys FNum +
// F<i>Ac/F<i>Min/F<i>Max, values as fpe2 (BE u16 / 4) or flt. Direct port
// of SwiftTempBar's FanReader (refs/stb_FanReader.swift); the SMC protocol
// plumbing moved to the shared SMCReader in v0.5 so the power sampler can
// reuse it (PDTR wall power).
struct FanSample {
    let index: Int
    let currentRPM: Double
    let minRPM: Double
    let maxRPM: Double
}

final class FanSampler {
    private let store: SettingsStore
    init(store: SettingsStore = .shared) { self.store = store }

    func sample() -> [FanSample]? {
        let cfg = store.settings.sensors
        guard let smc = SMCReader() else { return nil }

        guard let count = smc.readUI8(cfg.fanCountKey) else { return nil }
        var fans: [FanSample] = []
        for i in 0..<min(Int(count), 32) {
            let speedKey = String(format: cfg.fanSpeedKeyFormat, i)
            let minKey = String(format: cfg.fanMinKeyFormat, i)
            let maxKey = String(format: cfg.fanMaxKeyFormat, i)
            let current = smc.readRPM(speedKey, types: cfg.fanValueTypes) ?? 0
            let minRPM = smc.readRPM(minKey, types: cfg.fanValueTypes) ?? 0
            let maxRPM = smc.readRPM(maxKey, types: cfg.fanValueTypes) ?? 0
            if current > 0 || minRPM > 0 || maxRPM > 0 {
                fans.append(FanSample(index: i, currentRPM: current, minRPM: minRPM, maxRPM: maxRPM))
            }
        }
        return fans
    }
}