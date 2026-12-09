import Foundation
import Shim

// Memory bandwidth from the IOReport "AMC Stats | Perf Counters" group:
// per-client DCS read/write byte counters (cumulative since boot), delta'd
// over the sampling interval → GB/s. Verified present on Apple Silicon
// (M2 Ultra probe: channels "DIE0 PCPU0 DCS RD" & "DIE0 GFX DCS WR", unit
// "B" — 255 channels in the group; same counter source macmon uses for
// bandwidth). On machines without the group the subscription yields nothing
// and sample() returns nil — the widget shows a placeholder instead of a
// fake flat line.
struct BandwidthSample {
    var readGBs: Double
    var writeGBs: Double
    var channelCount: Int = 0
}

final class BandwidthSampler {
    private var sub: UnsafeMutableRawPointer?       // +1, MRRelease on deinit
    private var subbed: UnsafeMutableRawPointer?    // +1 subscribed-channel dict
    private var prevSample: UnsafeMutableRawPointer?
    private var prevTime: CFTimeInterval = 0

    init() {
        var out: UnsafeMutableRawPointer?
        sub = MRSubscribeGroup("AMC Stats", "Perf Counters", &out)
        subbed = out
    }

    deinit {
        MRRelease(prevSample)
        MRRelease(subbed)
        MRRelease(sub)
    }

    /// Call once per tick. The first call establishes the baseline and
    /// returns nil; afterwards each call yields GB/s over the interval.
    func sample() -> BandwidthSample? {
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

        var rd = 0.0, wr = 0.0
        var found = false
        for i in 0..<n {
            guard let item = MRAccessArrayItem(arr, i) else { continue }
            // Byte counters only — the group also carries state channels
            // (empty unit) and other counters that mean nothing here.
            // NOTE: the unit string is literally "B" (no brackets — the
            // probe output's "[B]" was the probe's own formatting).
            guard cString(MRChannelUnit(item)) == "B" else { continue }
            let name = cString(MRChannelName(item))
            let v = Double(MRSimpleValue(item, 0))
            if name.hasSuffix("DCS RD") { rd += max(0, v); found = true }
            else if name.hasSuffix("DCS WR") { wr += max(0, v); found = true }
        }
        guard found else { return nil }
        return BandwidthSample(readGBs: rd / dt / 1e9, writeGBs: wr / dt / 1e9, channelCount: Int(n))
    }

    private func cString(_ p: UnsafeMutableRawPointer?) -> String {
        guard let p else { return "" }
        var buf = [CChar](repeating: 0, count: 256)
        let ok = buf.withUnsafeMutableBufferPointer { MRCStringCopy(p, $0.baseAddress!, 256) }
        return ok == 1 ? String(cString: &buf) : ""
    }
}