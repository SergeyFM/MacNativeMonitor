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

struct LogEntry {
    /// Stable id for the expand/collapse set (survives filter changes).
    var uid: UInt64 = 0
    /// Epoch seconds, parsed from the compact-log date+time+offset.
    var epoch: TimeInterval = 0
    /// compact-log time token without the UTC offset, e.g. "12:34:21.388".
    var time: String
    var level: String   // "E" or "F"
    var process: String
    var message: String
}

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
    /// Retained ring of entries (newest first, capped) for the error-list
    /// window; sourceCounts = per-process counts derived from it, desc.
    var entries: [LogEntry] = []
    var sourceCounts: [(process: String, count: Int)] = []
}

struct EccSample {
    var memoryType = ""
    var manufacturer = ""
    /// True when the platform report carries ECC error counters.
    var exposed = false
    var corrected = 0
    var uncorrected = 0
    /// macOS's private memory-error ledger (voltry-mac recipe): sqlite3 on
    /// /private/var/db/mmaintenanced/memory_errors.db, table ecc_errors_v2.
    /// Readable only through sudo (the directory belongs to _mmaintenanced).
    var ledgerAvailable = false
    var correctableEvents = 0
    var correctableCount = 0
    var uncorrectableEvents = 0
    var uncorrectableCount = 0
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
    private var entries: [LogEntry] = []
    private var uidSeq: UInt64 = 0

    /// "2026-12-13" + "13:21:42.862+0300" (offset optional — this machine's
    /// compact log carries local time without one) → epoch seconds.
    private static func epoch(date: String, time: String) -> TimeInterval? {
        var body = time
        var offSec: Int? = nil
        if let i = time.lastIndex(where: { $0 == "+" || $0 == "-" }),
           time.distance(from: i, to: time.endIndex) == 5 {
            let off = time[time.index(after: i)...]
            var o = (Int(off.prefix(2)) ?? 0) * 3600 + (Int(off.suffix(2)) ?? 0) * 60
            if time[i] == "-" { o = -o }
            offSec = o
            body = String(time[..<i])
        }
        let parts = body.split(separator: ".")
        let clock = parts[0].split(separator: ":")
        let dp = date.split(separator: "-")
        guard clock.count == 3, dp.count == 3,
              let y = Int(dp[0]), let mo = Int(dp[1]), let d = Int(dp[2]),
              let h = Int(clock[0]), let mi = Int(clock[1]), let s = Int(clock[2]) else { return nil }
        var ns = 0
        if parts.count > 1 {
            var frac = String(parts[1])
            if frac.count > 9 { frac = String(frac.prefix(9)) }
            while frac.count < 9 { frac.append("0") }
            ns = Int(frac) ?? 0
        }
        var cal = Calendar(identifier: .gregorian)
        if let offSec {
            cal.timeZone = TimeZone(secondsFromGMT: offSec) ?? cal.timeZone
        }
        var dc = DateComponents()
        dc.year = y; dc.month = mo; dc.day = d
        dc.hour = h; dc.minute = mi; dc.second = s; dc.nanosecond = ns
        return cal.date(from: dc)?.timeIntervalSince1970
    }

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
        var newEntries: [LogEntry] = []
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
            uidSeq += 1
            let t1 = String(t[1])
            newEntries.append(LogEntry(
                uid: uidSeq,
                epoch: Self.epoch(date: String(t[0]), time: t1) ?? Date().timeIntervalSince1970,
                time: t1.split(separator: "+", maxSplits: 1).first.map(String.init) ?? t1,
                level: String(type), process: proc, message: msg))
        }

        lock.withLock {
            totalE = tE; totalF = tF; totalMem = tMem
            lastMsg = lMsg; lastMemMsg = lMemMsg
            hasScanned = true
            // newest first, capped ring for the error-list window (big enough
            // for the 10 min / hour timeframe filters at ~20 entries/s)
            entries = Array((newEntries.reversed() + entries).prefix(30_000))
            var counts: [String: Int] = [:]
            for e in entries { counts[e.process, default: 0] += 1 }
            let sc = counts.map { (process: $0.key, count: $0.value) }
                .sorted { ($0.count, $0.process) > ($1.count, $1.process) }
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
                lastMessage: lMsg, memErrors: tMem, lastMemMessage: lMemMsg,
                entries: entries, sourceCounts: sc)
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

        // macOS's private memory-error ledger (voltry-mac recipe): the one
        // real error counter Apple Silicon ships. sudo -n first (cached
        // ticket / NOPASSWD), then a plain read in case the directory ever
        // opens up; nil = ledger unreadable → fall through.
        let ledger = readLedger()
        let ledgerOn = ledger != nil
        let cEvents = ledger?.0 ?? 0, cCount = ledger?.1 ?? 0
        let uEvents = ledger?.2 ?? 0, uCount = ledger?.3 ?? 0

        let status: String
        if ledgerOn {
            status = "macOS memory error log: \(cCount) corrected · \(uCount) uncorrected errors"
        } else if exposed {
            status = "ECC: \(corrected) corrected · \(uncorrected) uncorrected"
        } else {
            let kind = type.isEmpty ? "RAM" : type
            status = "\(kind)\(man.isEmpty ? "" : " · \(man)") — ECC counters not exposed"
        }
        let s = EccSample(memoryType: type, manufacturer: man, exposed: exposed,
                          corrected: corrected, uncorrected: uncorrected,
                          ledgerAvailable: ledgerOn,
                          correctableEvents: cEvents, correctableCount: cCount,
                          uncorrectableEvents: uEvents, uncorrectableCount: uCount,
                          statusLine: status)
        lock.withLock { cached = s }
    }

    /// (correctableEvents, correctableCount, uncorrectableEvents, uncorrectableCount)
    /// from ecc_errors_v2, or nil when the db cannot be opened. The classes
    /// CTE guarantees both rows even on an empty table (0 = 0 errors).
    private func readLedger() -> (Int, Int, Int, Int)? {
        let q = """
        WITH classes(correctable,label) AS (VALUES(1,'correctable'),(0,'uncorrectable')) \
        SELECT c.correctable AS correctable, COUNT(e.ID) AS event_rows, \
        COALESCE(SUM(e.count),0) AS reported_count FROM classes c \
        LEFT JOIN ecc_errors_v2 e ON e.correctable=c.correctable \
        GROUP BY c.correctable ORDER BY c.correctable DESC;
        """
        let db = "file:/private/var/db/mmaintenanced/memory_errors.db?readonly_shm=1"
        for prefix in [["/usr/bin/sudo", "-n", "--"], []] {
            let args = prefix + ["/usr/bin/sqlite3", "-readonly", "-json", db, q]
            guard let out = runTool(args[0], Array(args.dropFirst())),
                  let data = out.data(using: .utf8),
                  let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  rows.count == 2 else { continue }
            var cE = 0, cC = 0, uE = 0, uC = 0
            for r in rows {
                let corr = (r["correctable"] as? Int) ?? 0
                let ev = (r["event_rows"] as? Int) ?? 0
                let cnt = (r["reported_count"] as? Int) ?? 0
                if corr == 1 { cE = ev; cC = cnt } else { uE = ev; uC = cnt }
            }
            return (cE, cC, uE, uC)
        }
        return nil
    }

    private func firstInt(_ s: String) -> Int {
        var digits = ""
        for ch in s {
            if ch.isNumber { digits.append(ch) } else if !digits.isEmpty { break }
        }
        return Int(digits) ?? 0
    }
}