import Foundation

// CPU/GPU die temperatures via the private-but-stable IOHID thermal sensor
// path (IOHIDEventSystemClient + Apple ARMPMU temperature sensors).
// Direct port of SwiftTempBar's TemperatureReader (refs/stb_TemperatureReader.swift):
// name-filter first (copyProperty is cheap), read events only for matches
// (copyEvent costs ~1.3 ms per sensor).
struct TempSensorReading {
    let name: String
    let celsius: Double
}

struct TempSample {
    var cpuSensors: [TempSensorReading] = []
    var gpuSensors: [TempSensorReading] = []
    var otherSensors: [TempSensorReading] = []
    /// v0.5: storage (NAND) temperature — captured from the sensors that
    /// would otherwise be excluded, surfaced as a dedicated SSD reading.
    var ssdTempC: Double?

    var cpuAvg: Double? { avg(cpuSensors) }
    var cpuMax: Double? { cpuSensors.map(\.celsius).max() }
    var gpuAvg: Double? { avg(gpuSensors) }
    var gpuMax: Double? { gpuSensors.map(\.celsius).max() }

    private func avg(_ xs: [TempSensorReading]) -> Double? {
        xs.isEmpty ? nil : xs.map(\.celsius).reduce(0, +) / Double(xs.count)
    }
}

final class TemperatureSampler {
    private let store: SettingsStore
    init(store: SettingsStore = .shared) { self.store = store }

    // MARK: dlopen'd IOHID entry points (SwiftTempBar pattern — avoids
    // depending on Swift's IOKit overlay exposing private headers)

    private typealias CreateFn = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
    private typealias SetMatchingFn = @convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Int32
    private typealias CopyServicesFn = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (UnsafeMutableRawPointer, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEventFn = @convention(c) (UnsafeMutableRawPointer, Int64, Int32, Int64) -> UnsafeMutableRawPointer?
    private typealias GetFloatValueFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Double

    private static let hidHandle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
    private static let fnCreate = loadSym(CreateFn.self, "IOHIDEventSystemClientCreate")
    private static let fnSetMatching = loadSym(SetMatchingFn.self, "IOHIDEventSystemClientSetMatching")
    private static let fnCopyServices = loadSym(CopyServicesFn.self, "IOHIDEventSystemClientCopyServices")
    private static let fnCopyProperty = loadSym(CopyPropertyFn.self, "IOHIDServiceClientCopyProperty")
    private static let fnCopyEvent = loadSym(CopyEventFn.self, "IOHIDServiceClientCopyEvent")
    private static let fnGetFloatValue = loadSym(GetFloatValueFn.self, "IOHIDEventGetFloatValue")

    private static func loadSym<T>(_ type: T.Type, _ name: String) -> T? {
        guard let handle = hidHandle, let sym = dlsym(handle, name) else { return nil }
        return unsafeBitCast(sym, to: T.self)
    }

    private static let kIOHIDEventTypeTemperature: Int64 = 15

    /// PrimaryUsagePage 0xff00 / PrimaryUsage 5 — Apple thermal sensors.
    private static let matchingDict: CFDictionary = {
        var page: Int32 = 0xff00
        var usage: Int32 = 5
        guard let pageNum = CFNumberCreate(kCFAllocatorDefault, .sInt32Type, &page),
              let usageNum = CFNumberCreate(kCFAllocatorDefault, .sInt32Type, &usage) else {
            return [:] as CFDictionary
        }
        return [
            "PrimaryUsagePage" as CFString: pageNum,
            "PrimaryUsage" as CFString: usageNum,
        ] as CFDictionary
    }()

    // MARK: name classification (SwiftTempBar predicates; configurable)

    /// Pattern rules: plain entries match as prefixes; an entry wrapped in
    /// leading '*' matches as a substring ("*CPU*"). Keeps the classifier
    /// adjustable per Mac model from Settings without a rebuild.
    private static func matches(_ name: String, _ patterns: [String]) -> Bool {
        for p in patterns where !p.isEmpty {
            if p.hasPrefix("*"), p.hasSuffix("*"), p.count > 1 {
                if name.contains(String(p.dropFirst().dropLast())) { return true }
            } else if p.hasPrefix("*") {
                if name.contains(String(p.dropFirst())) { return true }
            } else if p.hasSuffix("*") {
                if name.hasPrefix(String(p.dropLast())) { return true }
            } else if name.hasPrefix(p) {
                return true
            }
        }
        return false
    }

    private static func rawRelease(_ ptr: UnsafeMutableRawPointer) {
        Unmanaged<CFTypeRef>.fromOpaque(ptr).release()
    }

    // MARK: sampling

    func sample() -> TempSample? {
        guard let create = Self.fnCreate, let setMatching = Self.fnSetMatching,
              let copyServices = Self.fnCopyServices, let copyProperty = Self.fnCopyProperty,
              let copyEvent = Self.fnCopyEvent, let getFloatValue = Self.fnGetFloatValue
        else { return nil }

        // Rebuild the client each tick: private-API caching can go stale after
        // sensor hot-plug (SwiftTempBar comment). ~1.3 ms overhead is fine.
        guard let system = create(kCFAllocatorDefault) else { return nil }
        defer { Self.rawRelease(system) }
        _ = setMatching(system, Self.matchingDict)
        guard let services = copyServices(system)?.takeRetainedValue() else { return nil }

        let field = Int32(Self.kIOHIDEventTypeTemperature << 16)
        var result = TempSample()

        let count = CFArrayGetCount(services)
        for i in 0..<count {
            guard let raw = CFArrayGetValueAtIndex(services, i) else { continue }
            let ptr = UnsafeMutableRawPointer(mutating: raw)
            guard let name = copyProperty(ptr, "Product" as CFString)?.takeRetainedValue() as? String else { continue }
            guard let event = copyEvent(ptr, Self.kIOHIDEventTypeTemperature, 0, 0) else { continue }
            let value = getFloatValue(event, field)
            Self.rawRelease(event)
            let cfg = store.settings.sensors
            guard value >= cfg.tempMinCelsius, value < cfg.tempMaxCelsius else { continue }
            // v0.5: storage temperature becomes a dedicated SSD reading
            // instead of an anonymous "other" sensor — SSD thermals matter
            // under sustained IO. Checked BEFORE the exclude list so old
            // settings files that still exclude "NAND" keep working.
            if result.ssdTempC == nil, Self.matches(name, cfg.ssdTempNamePatterns) {
                result.ssdTempC = value
                continue
            }
            // v0.5: "PMU tcal" sensors are calibration references (constant
            // value, not real sensors) — skip instead of inflating "other".
            if name.hasPrefix("PMU tcal") { continue }
            if Self.matches(name, cfg.tempExcludeNamePatterns) { continue }
            let reading = TempSensorReading(name: name, celsius: value)
            if Self.matches(name, cfg.cpuTempNamePatterns) {
                result.cpuSensors.append(reading)
            } else if Self.matches(name, cfg.gpuTempNamePatterns) {
                result.gpuSensors.append(reading)
            } else {
                result.otherSensors.append(reading)
            }
        }
        result.cpuSensors.sort { $0.celsius > $1.celsius }
        result.gpuSensors.sort { $0.celsius > $1.celsius }
        return result
    }
}
