import Foundation
import Shim

struct VolumeSegment {
    let name: String
    let bytes: UInt64
}

/// v0.11: one mounted filesystem as shown on the Disks card. `segments` is
/// filled for the boot APFS container only (per-volume CapacityInUse from
/// `diskutil apfs list`); empty = the bar renders as a plain used block.
struct VolumeGroup {
    let name: String
    let mountPoint: String
    let total: UInt64
    let available: UInt64
    var segments: [VolumeSegment] = []

    var usedBytes: UInt64 { total > available ? total - available : 0 }
    var usedPct: Double { total > 0 ? Double(usedBytes) / Double(total) * 100 : 0 }
}

struct DiskSample {
    var volumes: [VolumeGroup] = []
    var readRate: Double?   // bytes/sec; nil = counter unavailable
    var writeRate: Double?
}

/// v0.11: cache of `diskutil apfs list -plist` (sudoless, ~0.3 s) — the only
/// source of PER-VOLUME usage inside an APFS container: statfs answers are
/// container-wide for every APFS mount ("/" and "/System/Volumes/Data" return
/// identical block counts), so the capacity bar would have no breakdown.
/// Fetched on a utility queue at most every 60 s (the user mounts/unmounts
/// volumes frequently — Keka/MacPacker/oMLX appeared mid-session); the sampler
/// never blocks on it: a cold or failed cache just means no segments (plain
/// bar), and the card's own totals never depend on this cache.
final class APFSContainerCache {
    struct Container {
        let capacityCeiling: UInt64
        let volumes: [(name: String, inUse: UInt64)]
    }

    static let shared = APFSContainerCache()

    private let lock = NSLock()
    private var containers: [Container] = []
    private var lastFetch: TimeInterval = 0
    private var fetching = false

    /// Kick a refresh when the cache is older than 60 s (or never fetched).
    /// Non-blocking: spawns at most one background fetch.
    func maybeRefresh() {
        lock.lock()
        let stale = Date().timeIntervalSince1970 - lastFetch > 60
        let busy = fetching
        lock.unlock()
        guard stale, !busy else { return }
        lock.lock(); fetching = true; lock.unlock()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            var result: [Container] = []
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
            proc.arguments = ["apfs", "list", "-plist"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                if proc.terminationStatus == 0,
                   let root = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
                   let arr = root["Containers"] as? [[String: Any]] {
                    for c in arr {
                        guard let ceiling = (c["CapacityCeiling"] as? NSNumber)?.uint64Value else { continue }
                        var vols: [(String, UInt64)] = []
                        if let vArr = c["Volumes"] as? [[String: Any]] {
                            for v in vArr {
                                guard let name = v["Name"] as? String,
                                      let inUse = (v["CapacityInUse"] as? NSNumber)?.uint64Value,
                                      inUse > 0 else { continue }   // skip empty snapshot slots
                                vols.append((name, inUse))
                            }
                        }
                        result.append(Container(capacityCeiling: ceiling, volumes: vols))
                    }
                }
            } catch {
                result = []   // diskutil missing/failed → keep the plain bar
            }
            guard let self else { return }
            self.lock.lock()
            if !result.isEmpty { self.containers = result }   // failed fetch keeps the old data
            self.lastFetch = Date().timeIntervalSince1970
            self.fetching = false
            self.lock.unlock()
        }
    }

    /// The container whose CapacityCeiling matches `total` (the boot
    /// container's ceiling equals statfs f_blocks*f_bsize exactly — verified
    /// on this machine: 994,662,584,320 B). 1 % tolerance absorbs accounting
    /// differences; the closest match wins, so a same-size impostor can't
    /// take the slot.
    func container(matchingTotal total: UInt64) -> Container? {
        lock.lock(); defer { lock.unlock() }
        guard total > 0 else { return nil }
        var best: Container?
        var bestDist = UInt64.max
        for c in containers {
            let d = c.capacityCeiling > total ? c.capacityCeiling - total : total - c.capacityCeiling
            if d < bestDist { bestDist = d; best = c }
        }
        if let best, Double(bestDist) / Double(total) <= 0.01 { return best }
        return nil
    }
}

/// Mounted-volume list via statfs("/"), ("/System/Volumes/Data") and
/// /Volumes/*, deduplicated by (total, available) — "/" and its Data volume
/// share one APFS container and report identical numbers. Read/write rates via
/// IOKit's MRDiskBytes counters (same source iStat Menus uses).
/// v0.11: the boot group ("/") additionally joins the APFSContainerCache to
/// split container usage into per-volume segments (System/Data/VM/…).
final class DiskSampler {
    private var prev: (r: UInt64, w: UInt64, wall: TimeInterval)?

    func sample() -> DiskSample {
        var rs = DiskSample()
        APFSContainerCache.shared.maybeRefresh()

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
            var group = VolumeGroup(name: name.isEmpty ? "System" : name, mountPoint: p,
                                     total: total, available: avail)
            // v0.11: boot container → per-volume segments from the apfs cache
            // (statfs answers are container-wide, so the breakdown only exists
            // in `diskutil apfs list`). Cold/failed cache → no segments.
            if p == "/", let container = APFSContainerCache.shared.container(matchingTotal: total) {
                let base = group.name
                group.segments = container.volumes
                    .map { v in
                        // Label mapping: "<base> - Data" → "Data"; the system
                        // volume itself → "System"; others as-is (VM, Preboot,
                        // Recovery, Update, …).
                        let label: String
                        if v.name.hasSuffix(" - Data") { label = "Data" }
                        else if v.name == base { label = "System" }
                        else { label = v.name }
                        return VolumeSegment(name: label, bytes: v.inUse)
                    }
                    .sorted { $0.bytes > $1.bytes }   // biggest chunk first
            }
            rs.volumes.append(group)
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