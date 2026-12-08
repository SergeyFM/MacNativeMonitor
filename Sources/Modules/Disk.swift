import Foundation
import Shim

// Disk capacity via statfs (per mounted volume) + aggregate read/write rates
// from IOBlockStorageDriver statistics (macmon's disk_bytes() recipe, via
// the MRDiskBytes shim helper).
struct VolumeSample {
    let name: String
    let mountPoint: String
    let total: UInt64
    let available: UInt64
    var usedPct: Double {
        total > 0 ? Double(total - available) / Double(total) * 100 : 0
    }
}

struct DiskSample {
    var volumes: [VolumeSample] = []
    var readRate: Double?   // bytes/sec
    var writeRate: Double?
}

final class DiskSampler {
    private var prev: (r: UInt64, w: UInt64, wall: TimeInterval)?

    func sample() -> DiskSample {
        var rs = DiskSample()

        // Mounted volumes: core system paths + anything under /Volumes.
        var paths = ["/", "/System/Volumes/Data"]
        if let items = try? FileManager.default.contentsOfDirectory(atPath: "/Volumes") {
            for it in items.sorted() where !it.hasSuffix(".background") {
                paths.append("/Volumes/\(it)")
            }
        }
        // APFS reports the same container for / and /System/Volumes/Data —
        // dedupe by (total, available) so each volume shows once (v0.1 rule;
        // two distinct volumes would need identical size AND free space).
        var seen = Set<String>()
        for p in paths {
            var buf = statfs()
            guard statfs(p, &buf) == 0 else { continue }
            let total = UInt64(buf.f_blocks) * UInt64(buf.f_bsize)
            let avail = UInt64(buf.f_bavail) * UInt64(buf.f_bsize)
            guard total > 1 << 20 else { continue }
            let key = "\(total):\(avail)"
            guard seen.insert(key).inserted else { continue }
            // Prefer the real volume name ("Macintosh HD") over the mount path.
            var name = (p as NSString).lastPathComponent
            if let vals = try? URL(fileURLWithPath: p).resourceValues(forKeys: [.volumeNameKey]) {
                let vn = vals.volumeName ?? ""
                if !vn.isEmpty { name = vn }
            }
            if p == "/" && name == "" { name = "System" }
            rs.volumes.append(VolumeSample(name: name.isEmpty ? "System" : name, mountPoint: p, total: total, available: avail))
        }

        // Aggregate storage I/O rates.
        var r: UInt64 = 0
        var w: UInt64 = 0
        if MRDiskBytes(&r, &w) == 1 {
            let now = Date().timeIntervalSince1970
            if let p = prev {
                let dt = now - p.wall
                if dt > 0.05 {
                    // Counter resets (e.g. a mounted/unmounted disk image
                    // re-creating its IOBlockStorageDriver service) make the
                    // delta wrap — reject implausible rates instead of showing
                    // nonsense like 25 GB/s.
                    let rr = Double(r &- p.r) / dt
                    let ww = Double(w &- p.w) / dt
                    if rr >= 0, rr < 10e9 { rs.readRate = rr }
                    if ww >= 0, ww < 10e9 { rs.writeRate = ww }
                }
            }
            prev = (r, w, now)
        }
        return rs
    }
}
