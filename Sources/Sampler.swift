import Foundation

// One polling result: every module's reading at one point in time.
struct Sample {
    var wall: TimeInterval = Date().timeIntervalSince1970
    var cpu: CPUTimeSample?
    var mem: MemorySample?
    var temp: TempSample?
    var fans: [FanSample]?
    var power: PowerSample?
    var bw: BandwidthSample?
    var gpu: GpuSample?
    var net: NetSample?
    var disk: DiskSample?
    var procs: ProcSample?
    /// v0.12: P/E cluster + GPU frequencies (nil until the sampler's second
    /// tick establishes its IOReport delta baseline).
    var freq: FrequencySample?
    /// v0.15: unified-log error/fault counters and the ECC/memory surface.
    var logErr: LogErrorSample?
    var ecc: EccSample?
    /// v0.5: OS-level thermal pressure (ProcessInfo.ThermalState):
    /// 0 = nominal, 1 = fair, 2 = serious, 3 = critical.
    var thermalState: Int32 = 0
}

// Rolling history for the graphs. Capacity is derived live from the
// configured timeframe + refresh interval (v0.4) instead of a fixed count.
final class History {
    /// Hard memory cap per series (v0.7, raised v0.16l): 24 h at the 0.5 s
    /// interval needs 172 800 samples; beyond the cap the oldest samples are
    /// dropped, so a 24 h view at very fast intervals shows as much history
    /// as fits.
    static let maxSamples = 180_000
    static let maxFans = 8

    /// v0.4: samples RETAINED — derived from the maximum window (24 h), not
    /// the currently selected timeframe, so switching timeframes never drops
    /// history and 3 h / 6 h immediately show the stored data. What a graph
    /// DISPLAYS is still limited to the selected timeframe (GraphView).
    var capacity: Int {
        let sps = max(0.05, SettingsStore.shared.settings.refreshInterval)
        let want = Int(ceil(MonitorSettings.maxGraphWindow / sps))
        return min(Self.maxSamples, max(8, want))
    }

    var cpuPct: [Double] = []
    var memPct: [Double] = []
    var gpuUtilPct: [Double] = []
    var gpuMemPct: [Double] = []
    var chipWatts: [Double] = []
    var cpuWatts: [Double] = []
    var gpuWatts: [Double] = []
    /// v0.11: total system draw from SMC (PDTR) — wall power incl. conversion
    /// losses; the Power graph plots it as the "Total" series.
    var wallWatts: [Double] = []
    var netRx: [Double] = []
    var netTx: [Double] = []
    var diskRead: [Double] = []
    var diskWrite: [Double] = []
    /// v0.5: DRAM read/write bandwidth (GB/s) per tick.
    var bwReadGB: [Double] = []
    var bwWriteGB: [Double] = []
    var tempCPU: [Double] = []
    var tempGPU: [Double] = []
    /// v0.12: cluster + GPU frequencies in MHz (CPU card frequency chart).
    var freqPMHz: [Double] = []
    var freqEMHz: [Double] = []
    var freqGMHz: [Double] = []
    /// Per-fan-index RPM history (v0.3): one ring buffer per fan, so the
    /// fans graph can overlay every fan on one chart.
    var fanRPM: [[Double]] = []

    func append(_ s: Sample) {
        let cap = capacity
        func push(_ arr: inout [Double], _ v: Double?) {
            if let v { arr.append(v) }
            if arr.count > cap { arr.removeFirst(arr.count - cap) }
        }
        push(&cpuPct, s.cpu?.totalPct)
        push(&memPct, s.mem?.usedPct)
        push(&gpuUtilPct, s.gpu?.utilPct)
        if let g = s.gpu, g.allocBytes > 0 {
            push(&gpuMemPct, Double(g.inUseBytes) / Double(g.allocBytes) * 100)
        }
        push(&chipWatts, s.power?.chipWatts)
        push(&cpuWatts, s.power?.cpuWatts)
        push(&gpuWatts, s.power?.gpuWatts)
        push(&wallWatts, s.power?.dcInWatts)
        push(&bwReadGB, s.bw?.readGBs)
        push(&bwWriteGB, s.bw?.writeGBs)
        push(&netRx, s.net?.rxBytesPerSec)
        push(&netTx, s.net?.txBytesPerSec)
        push(&diskRead, s.disk?.readRate)
        push(&diskWrite, s.disk?.writeRate)
        push(&tempCPU, s.temp?.cpuMax)
        push(&tempGPU, s.temp?.gpuMax)
        push(&freqPMHz, s.freq?.pMHz)
        push(&freqEMHz, s.freq?.eMHz)
        push(&freqGMHz, s.freq?.gpuMHz)
        if let fans = s.fans, !fans.isEmpty {
            while fanRPM.count < min(fans.count, Self.maxFans) { fanRPM.append([]) }
            for (i, f) in fans.prefix(Self.maxFans).enumerated() {
                fanRPM[i].append(f.currentRPM)
                if fanRPM[i].count > cap {
                    fanRPM[i].removeFirst(fanRPM[i].count - cap)
                }
            }
        }
    }
}

// Orchestrates all module samplers. Ticks run on a background queue (the
// IOHID temperature scan costs ~1 ms per sensor); results are delivered on
// the main thread. Overlapping ticks are skipped, never queued.
final class Sampler {
    private let store: SettingsStore
    private let cpu = CPUTimeSampler()
    private let mem = MemorySampler()
    private let temp: TemperatureSampler
    private let fans: FanSampler
    private let power: PowerSampler
    private let bw = BandwidthSampler()
    private let gpu: GpuSampler
    private let net = NetworkSampler()
    private let disk = DiskSampler()
    private let procs = ProcessSampler()
    private let freqSampler: FrequencySampler
    private let logErr = UnifiedLogSampler()
    private let ecc = MemoryEccSampler()
    let history = History()
    private var ticking = false
    private var timer: Timer?
    private var onSample: ((Sample) -> Void)?

    init(store: SettingsStore = .shared) {
        self.store = store
        self.temp = TemperatureSampler(store: store)
        self.fans = FanSampler(store: store)
        self.power = PowerSampler(store: store)
        self.gpu = GpuSampler(store: store)
        self.freqSampler = FrequencySampler(store: store)
    }

    func tickSync(procsForce: Bool = false) -> Sample {
        var s = Sample()
        s.cpu = cpu.sample()
        s.mem = mem.sample()
        s.temp = temp.sample()
        s.fans = fans.sample()
        s.power = power.sample()
        s.bw = bw.sample()
        s.gpu = gpu.sample()
        s.net = net.sample()
        s.disk = disk.sample()
        s.freq = freqSampler.sample()
        s.logErr = logErr.sample()
        s.ecc = ecc.sample()
        s.thermalState = Int32(ProcessInfo.processInfo.thermalState.rawValue)
        // v0.4: the process list republishes on its own 5 s cadence with
        // 10 s averages; `procsForce` bypasses the cadence (selftest).
        s.procs = procs.sample(force: procsForce)
        history.append(s)
        return s
    }

    /// Start polling. `interval` defaults to the configured refresh interval.
    func start(interval: TimeInterval? = nil, onSample: @escaping (Sample) -> Void) {
        self.onSample = onSample
        timer?.invalidate()
        let iv = interval ?? store.settings.refreshInterval
        timer = Timer.scheduledTimer(withTimeInterval: iv, repeats: true) { [weak self] _ in
            guard let self, !self.ticking else { return }
            self.ticking = true
            DispatchQueue.global(qos: .userInitiated).async {
                let s = self.tickSync()
                DispatchQueue.main.async {
                    self.ticking = false
                    self.onSample?(s)
                }
            }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
    }

    /// Re-arm after the refresh-interval setting changed (no-op if not started).
    func reschedule(interval: TimeInterval) {
        guard timer != nil, let onSample else { return }
        start(interval: interval, onSample: onSample)
    }
}

// MARK: - Headless verification (./MacNativeMonitor --selftest)

enum SelfTest {
    static func run() -> Int32 {
        let sampler = Sampler()
        _ = sampler.tickSync() // baseline tick (power/rates need two samples)
        Thread.sleep(forTimeInterval: 2.0)
        let s = sampler.tickSync(procsForce: true) // force: verify the 10 s-average path

        var out: [String: Any] = [:]
        out["system"] = [
            "chip": SystemInfo.chipName,
            "model": SystemInfo.model,
            "physicalCores": SystemInfo.physicalCores,
            "memGB": Double(SystemInfo.totalMemory) / 1e9,
            "os": SystemInfo.osVersion,
            "bootEpoch": SystemInfo.bootSeconds,
            "thermalState": Int(s.thermalState),
        ]
        if let c = s.cpu {
            out["cpu"] = ["totalPct": c.totalPct, "coreCount": c.coreCount, "corePct": c.corePct]
        }
        if let m = s.mem {
            out["mem"] = [
                "usedGB": Double(m.usedBytes) / 1e9, "totalGB": Double(m.totalBytes) / 1e9,
                "wiredGB": Double(m.wiredBytes) / 1e9, "compressedGB": Double(m.compressedBytes) / 1e9,
                "swapUsedGB": Double(m.swapUsedBytes) / 1e9, "swapTotalGB": Double(m.swapTotalBytes) / 1e9,
                "statusLevel": m.statusLevel.map { Int($0) as Any } ?? NSNull(),
                "pressureLevel": m.pressureLevel.map { Int($0) as Any } ?? NSNull(),
            ]
        }
        if let t = s.temp {
            let all = t.cpuSensors + t.gpuSensors + t.otherSensors
            out["temp"] = [
                "cpuAvg": t.cpuAvg.map({ $0 as Any }) ?? NSNull(), "cpuMax": t.cpuMax.map({ $0 as Any }) ?? NSNull(), "cpuCount": t.cpuSensors.count,
                "gpuAvg": t.gpuAvg.map({ $0 as Any }) ?? NSNull(), "gpuMax": t.gpuMax.map({ $0 as Any }) ?? NSNull(), "gpuCount": t.gpuSensors.count,
                "otherCount": t.otherSensors.count,
                "ssdTempC": t.ssdTempC.map({ $0 as Any }) ?? NSNull(),
                "sensors": all.map { ["name": $0.name, "celsius": $0.celsius] },
            ]
        }
        if let f = s.fans {
            out["fans"] = f.map { ["index": $0.index, "rpm": $0.currentRPM, "min": $0.minRPM, "max": $0.maxRPM] }
        }
        if let p = s.power {
            out["power"] = [
                "chipW": p.chipWatts.map({ $0 as Any }) ?? NSNull(), "cpuW": p.cpuWatts.map({ $0 as Any }) ?? NSNull(), "gpuW": p.gpuWatts.map({ $0 as Any }) ?? NSNull(),
                "aneW": p.aneWatts.map({ $0 as Any }) ?? NSNull(), "ramW": p.ramWatts.map({ $0 as Any }) ?? NSNull(), "dcsW": p.dcsWatts.map({ $0 as Any }) ?? NSNull(),
                "gpuSramW": p.gpuSramWatts.map({ $0 as Any }) ?? NSNull(), "channels": p.channelCount,
                "dcInW": p.dcInWatts.map({ $0 as Any }) ?? NSNull(),
            ]
        }
        if let b = s.bw {
            out["bandwidth"] = ["readGBs": b.readGBs, "writeGBs": b.writeGBs, "channels": b.channelCount]
        }
        if let g = s.gpu {
            out["gpu"] = ["allocGB": Double(g.allocBytes) / 1e9, "inUseGB": Double(g.inUseBytes) / 1e9,
                          "utilPct": g.utilPct.map({ $0 as Any }) ?? NSNull()]
        }
        if let n = s.net {
            out["net"] = ["rxMBs": n.rxBytesPerSec / 1e6, "txMBs": n.txBytesPerSec / 1e6,
                          "totalRxGB": Double(n.totalRx) / 1e9, "totalTxGB": Double(n.totalTx) / 1e9]
        }
        if let d = s.disk {
            out["disk"] = [
                "volumes": d.volumes.map { ["name": $0.name, "mount": $0.mountPoint,
                                             "totalGB": Double($0.total) / 1e9, "availGB": Double($0.available) / 1e9,
                                             "segments": $0.segments.map { ["name": $0.name, "GB": Double($0.bytes) / 1e9] }] },
                // v0.11 fix: rates are bytes/sec — the old code printed raw
                // B/s under MB/s keys (values off by 1e6).
                "readMBs": d.readRate.map { $0 / 1e6 as Any } ?? NSNull(),
                "writeMBs": d.writeRate.map { $0 / 1e6 as Any } ?? NSNull(),
            ]
        }
        if let pr = s.procs {
            func row(_ r: ProcRow) -> [String: Any] {
                ["pid": Int(r.pid), "name": r.name, "rssMB": Double(r.rss) / 1e6,
                 "cpuPct": r.cpuPct, "cpuSec": r.cpuSeconds]
            }
            out["procs"] = ["count": pr.processCount, "topCPU": pr.topCPU.map(row), "topMem": pr.topMemory.map(row)]
        }
        if let f = s.freq {
            // v0.12: cluster + GPU frequencies; coreClusters verifies the
            // host-core → P/E mapping ("e"/"m"/"p" per host_processor_info index).
            out["freq"] = [
                "pcpuMHz": f.pMHz.map({ $0 as Any }) ?? NSNull(),
                "ecpuMHz": f.eMHz.map({ $0 as Any }) ?? NSNull(),
                "mmhz": f.mMHz.map({ $0 as Any }) ?? NSNull(),
                "gpuMHz": f.gpuMHz.map({ $0 as Any }) ?? NSNull(),
                "pCores": f.pCoreCount, "eCores": f.eCoreCount, "mCores": f.mCoreCount,
                "coreClusters": f.coreClusters.map { c in c == .e ? "e" : (c == .m ? "m" : "p") },
            ]
        }

        if let l = s.logErr {
            out["logerr"] = [
                "errors60s": l.errors60s, "faults60s": l.faults60s,
                "totalErrors": l.totalErrors, "totalFaults": l.totalFaults,
                "memErrors": l.memErrors,
                "lastMessage": l.lastMessage.map({ $0 as Any }) ?? NSNull(),
            ]
        }
        if let e = s.ecc {
            out["ecc"] = [
                "memoryType": e.memoryType, "manufacturer": e.manufacturer,
                "exposed": e.exposed, "corrected": e.corrected, "uncorrected": e.uncorrected,
                "ledgerAvailable": e.ledgerAvailable,
                "correctableCount": e.correctableCount, "uncorrectableCount": e.uncorrectableCount,
                "statusLine": e.statusLine,
            ]
        }

        let valid = JSONSerialization.isValidJSONObject(out)
        guard valid,
              let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            FileHandle.standardError.write("selftest: JSON encoding failed\n".data(using: .utf8)!)
            return 1
        }
        print(text)
        // Success = the two core modules produced readings.
        return (s.cpu != nil && s.mem != nil) ? 0 : 1
    }
}
