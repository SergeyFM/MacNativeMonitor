import Foundation

// v0.15: the two "errors" surfaces researched for this release.
//
// 1. macOS unified log. Error entries carry messageType 16 (level "E"),
//    faults messageType 17 (level "F") — verified empirically on macOS 26
//    (24 h census: 1.62 M E / 12.8 K F entries, none at level 4). The
//    sampler scans incrementally: every 15 s only the slice since its
//    previous query, so a tick costs one small `log show` on a utility
//    queue. A 15-minute pre-roll at init gives an instant baseline instead
//    of zeros. (A full 24 h scan times out at ~1.6 M entries — exactly why
//    the window is incremental.)
//
// 2. ECC / memory errors. Probe results on M2 Ultra (mac14,14): SMC has no
//    ECC keys; IORegistry carries only the platform boot flag
//    `l2-ecc-correctable-panic` (L2 cache, not DRAM); the IOReport
//    "AMC Stats | Perf Counters" DCS RAS/CAS channels turn out to be DRAM
//    row/column command counters (tens of thousands per second at idle),
//    not errors; sysctl and nvram are silent. Intel Macs DO expose per-
//    module ECC error tables through `system_profiler SPMemoryDataType`,
//    so that report is parsed and everything else degrades to
//    "ECC counters not exposed" instead of a fake zero.

struct LogErrorSample {
    /// E / F entries inside the trailing 60 s window.
    var errors60s = 0
    var faults60s = 0
    /// Cumulative since the sampler started (includes the 15 m pre-roll).
    var totalErrors = 0
    var totalFaults = 0
    /// Newest E/F entry as "process — message".
    var lastMessage: String?
    /// Entries whose message mentions ECC / correctable / uncorrectable /
    /// memory error at any level — the memory-error subset of the log.
    var memErrors = 0
    var lastMemMessage: String?
}

struct EccSample {
    var memoryType = ""
    var manufacturer = ""
    /// True when the platform report carries ECC error counters.
    var exposed = false
    var corrected = 0
    var uncorrected = 0
    /// Ready-to-render first line for the widget.
    var statusLine = ""
}

// MARK: - Shared tool runner

/// Runs a CLI tool and returns its stdout (nil when it cannot launch).
private func runTool(_ path: String, _ args: [String]) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = Pipe()
    do { try p.run() } catch { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(data: data, encoding: .utf8)
}

// MARK: - Unified log errors

final class UnifiedLogSampler {
    private static let refreshInterval: TimeInterval = 15
    private static let predicate = """
    (messageType == 16 OR messageType == 17 \
     OR message CONTAINS[c] "correctable" OR message CONTAINS[c] "uncorrectable" \
     OR message CONTAINS[c] "ECC" OR message CONTAINS[c] "memory error")
    """

    private let queue = DispatchQueue(label: "mnm.unifiedlog", qos: .utility)
    private let lock = NSLock()
    private var slices: [(start: Date, end: Date, errors: Int, faults: Int)] = []
    private var lastQuery = Date().addingTimeInterval(-15 * 60)
    private var totalE = 0
    private var totalF = 0
    private var totalMem = 0
    private var lastMsg: String?
    private var lastMemMsg: String?
    private var cached = LogErrorSample()
    private var busy = false
    private var hasScanned = false

    /// Returns the latest snapshot; the FIRST call scans synchronously (the
    /// tick already runs on a background queue, and a 15-minute window costs
    /// ~1-2 s once), afterwards a background rescan whenever the previous
    /// query is older than the refresh interval. Returns nil until the first
    /// scan landed so the widget can show a scanning state instead of zeros.
    func sample() -> LogErrorSample? {
        if !lock.withLock({ hasScanned }) {
            scan()
            return lock.withLock { cached }
        }
        let due = lock.withLock {
            !busy && Date().timeIntervalSince(lastQuery) >= Self.refreshInterval
        }
        if due {
            lock.withLock { busy = true }
            queue.async { [weak self] in self?.scan() }
        }
        return lock.withLock { cached }
    }

    private func scan() {
        defer { lock.withLock { busy = false } }
        let (from, now) = lock.withLock { (lastQuery, Date()) }
        lock.withLock { lastQuery = now }

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let text = runTool("/usr/bin/log", [
            "show", "--start", df.string(from: from),
            "--predicate", Self.predicate, "--style", "compact",
        ]) ?? ""

        var sliceE = 0, sliceF = 0
        var tE = totalE, tF = totalF, tMem = totalMem
        var lMsg = lastMsg, lMemMsg = lastMemMsg
        for raw in text.split(separator: "\n") {
            // compact style: "2026-12-13 12:12:59.123456+0300 E kernel[0]: msg"
            // (date and time+offset are ONE token → type at index 2)
            let t = raw.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard t.count >= 5, t[2].count == 1, "EFWID".contains(t[2]) else { continue }
            let proc = String(t[3].split(separator: "[", maxSplits: 1)[0])
            let msg = String(t[4])
            let isMem = msg.contains("correctable") || msg.contains("uncorrectable")
                || msg.contains("ECC") || msg.lowercased().contains("memory error")
            if isMem {
                tMem += 1
                lMemMsg = "\(proc) — \(msg)"
            }
            let type = t[2]
            guard type == "E" || type == "F" else { continue }
            if type == "E" { tE += 1; sliceE += 1 } else { tF += 1; sliceF += 1 }
            lMsg = "\(proc) — \(msg)"
        }

        lock.withLock {
            totalE = tE; totalF = tF; totalMem = tMem
            lastMsg = lMsg; lastMemMsg = lMemMsg
            hasScanned = true
            slices.append((start: from, end: now, errors: sliceE, faults: sliceF))
            let keep = now.addingTimeInterval(-120)
            slices.removeAll { $0.end < keep }
            // 60 s window: each slice contributes weighted by how much of
            // its interval falls inside the window — the first slice spans
            // the 15-minute pre-roll and must not count whole inside 60 s.
            let winStart = now.addingTimeInterval(-60)
            var e60 = 0, f60 = 0
            for sl in slices where sl.end > winStart {
                let span = sl.end.timeIntervalSince(sl.start)
                guard span > 0 else { continue }
                let overlap = min(sl.end.timeIntervalSince1970, now.timeIntervalSince1970)
                    - max(sl.start.timeIntervalSince1970, winStart.timeIntervalSince1970)
                guard overlap > 0 else { continue }
                let w = overlap / span
                e60 += Int(Double(sl.errors) * w)
                f60 += Int(Double(sl.faults) * w)
            }
            cached = LogErrorSample(
                errors60s: e60, faults60s: f60,
                totalErrors: tE, totalFaults: tF,
                lastMessage: lMsg, memErrors: tMem, lastMemMessage: lMemMsg)
        }
    }
}

// MARK: - ECC / memory errors

final class MemoryEccSampler {
    private static let ttl: TimeInterval = 600
    private let queue = DispatchQueue(label: "mnm.ecc", qos: .utility)
    private let lock = NSLock()
    private var cached = EccSample()
    private var lastFetch = Date.distantPast
    private var busy = false

    func sample() -> EccSample {
        let due = lock.withLock {
            !busy && Date().timeIntervalSince(lastFetch) >= Self.ttl
        }
        if due {
            lock.withLock { busy = true; lastFetch = Date() }
            queue.async { [weak self] in self?.fetch() }
        }
        return lock.withLock { cached }
    }

    private func fetch() {
        defer { lock.withLock { busy = false } }
        guard let text = runTool("/usr/sbin/system_profiler", ["SPMemoryDataType"]) else { return }
        var type = "", man = ""
        var corrected = 0, uncorrected = 0
        var exposed = false
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let lower = line.lowercased()
            if lower.hasPrefix("type:") && type.isEmpty {
                type = line.dropFirst("type:".count).trimmingCharacters(in: .whitespaces)
            }
            if lower.hasPrefix("manufacturer:") {
                man = line.dropFirst("manufacturer:".count).trimmingCharacters(in: .whitespaces)
            }
            if lower.contains("uncorrectable") { uncorrected += firstInt(line) }
            else if lower.contains("correctable") { corrected += firstInt(line) }
            if lower.contains("ecc")
                && (lower.contains("enabled") || lower.contains("yes") || lower.contains("supported")) {
                exposed = true
            }
        }
        if corrected > 0 || uncorrected > 0 { exposed = true }
        let status: String
        if exposed {
            status = "ECC: \(corrected) corrected · \(uncorrected) uncorrected"
        } else {
            let kind = type.isEmpty ? "RAM" : type
            status = "\(kind)\(man.isEmpty ? "" : " · \(man)") — ECC counters not exposed"
        }
        let s = EccSample(memoryType: type, manufacturer: man, exposed: exposed,
                          corrected: corrected, uncorrected: uncorrected, statusLine: status)
        lock.withLock { cached = s }
    }

    private func firstInt(_ s: String) -> Int {
        var digits = ""
        for ch in s {
            if ch.isNumber { digits.append(ch) } else if !digits.isEmpty { break }
        }
        return Int(digits) ?? 0
    }
}