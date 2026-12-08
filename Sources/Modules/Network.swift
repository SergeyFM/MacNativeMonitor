import Foundation
import Shim

// Network throughput summed over physical Ethernet/Wi-Fi interfaces, from
// 64-bit IFMIB counters (macmon's net_bytes() recipe — getifaddrs truncates
// counters to 32 bits on recent macOS). Rates are deltas between ticks.
struct NetSample {
    let rxBytesPerSec: Double
    let txBytesPerSec: Double
    let totalRx: UInt64
    let totalTx: UInt64
}

final class NetworkSampler {
    private var prev: (rx: UInt64, tx: UInt64, wall: TimeInterval)?

    func sample() -> NetSample? {
        var rx: UInt64 = 0
        var tx: UInt64 = 0
        guard MRNetBytes(&rx, &tx) == 1 else { return nil }
        let now = Date().timeIntervalSince1970

        var rxBps = 0.0
        var txBps = 0.0
        if let p = prev {
            let dt = now - p.wall
            if dt > 0.05 {
                let rr = Double(rx &- p.rx) / dt
                let tt = Double(tx &- p.tx) / dt
                // Reject wrapped deltas (interface re-creation resets counters).
                if rr >= 0, rr < 50e9 { rxBps = rr }
                if tt >= 0, tt < 50e9 { txBps = tt }
            }
        }
        prev = (rx, tx, now)
        return NetSample(rxBytesPerSec: max(0, rxBps), txBytesPerSec: max(0, txBps),
                         totalRx: rx, totalTx: tx)
    }
}
