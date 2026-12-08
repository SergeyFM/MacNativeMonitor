import Foundation
import Darwin

// Static machine description: chip, model, cores, RAM, OS, boot time.
// sysctl recipes ported from vladkens/macmon (sysctl_str/sysctl_u64, hw_native).
enum SystemInfo {
    static let chipName: String = sysctlStr("machdep.cpu.brand_string") ?? "Unknown chip"
    static let model: String = sysctlStr("hw.model") ?? "Mac"
    static let physicalCores: Int = Int(sysctlU64("hw.physicalcpu") ?? 0)
    static let logicalCores: Int = Int(sysctlU64("hw.logicalcpu") ?? 0)
    static let totalMemory: UInt64 = sysctlU64("hw.memsize") ?? 0
    static let osVersion: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion)\(v.patchVersion == 0 ? "" : ".\(v.patchVersion)")"
    }()

    /// Seconds since boot (kern.boottime = timeval). 0 when unreadable.
    static var uptime: TimeInterval {
        guard let boot = sysctlU64("kern.boottime") else { return 0 }
        // kern.boottime returns a struct timeval; the first 8 bytes are tv_sec.
        // Read it as two u32 halves packed little-endian would be wrong on
        // purpose: use the raw bytes path instead (see sysctlBootSec).
        return 0
    }

    static var bootSeconds: UInt64 {
        // timeval on 64-bit macOS: tv_sec (i64), tv_usec (i64)
        var tv = [Int64](repeating: 0, count: 2)
        var size = MemoryLayout<Int64>.size * 2
        // NB: buffer-pointer form — withUnsafeMutablePointer(to: &array) would
        // point at the Array struct and sysctl would clobber its internals.
        let rc = tv.withUnsafeMutableBufferPointer { bp in
            sysctlbyname("kern.boottime", bp.baseAddress, &size, nil, 0)
        }
        if rc == 0 && tv[0] > 1_600_000_000 {
            return UInt64(tv[0])
        }
        return 0
    }

    static var uptimeString: String {
        let boot = bootSeconds
        guard boot > 0 else { return "—" }
        let up = Int(Date().timeIntervalSince1970 - Double(boot))
        let d = up / 86400, h = (up % 86400) / 3600, m = (up % 3600) / 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }

    // MARK: sysctl helpers

    static func sysctlStr(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        return sysctlbyname(name, &buf, &size, nil, 0) == 0 ? String(cString: &buf) : nil
    }

    static func sysctlU64(_ name: String) -> UInt64? {
        var val: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        let ok = withUnsafeMutablePointer(to: &val) {
            sysctlbyname(name, $0, &size, nil, 0)
        }
        return ok == 0 ? val : nil
    }

    static func sysctlU32(_ name: String) -> UInt32? {
        var val: UInt32 = 0
        var size = MemoryLayout<UInt32>.size
        let ok = withUnsafeMutablePointer(to: &val) {
            sysctlbyname(name, $0, &size, nil, 0)
        }
        return ok == 0 ? val : nil
    }
}
