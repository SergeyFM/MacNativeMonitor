import Foundation
import AppKit

// MARK: - Configurable sensor model
//
// Everything model-specific lives here so the app can be pointed at a
// different Mac (Intel vs Apple Silicon, different fan/temp key naming)
// without a rebuild. Values are user-editable in Settings and travel with
// the exported settings JSON.

struct SensorConfig: Codable, Equatable {
    // SMC fan keys (AppleSMC user client, 80-byte param struct).
    var fanCountKey = "FNum"                 // ui8: number of fans
    var fanSpeedKeyFormat = "F%dAc"          // current RPM per fan index
    var fanMinKeyFormat = "F%dMn"            // minimum RPM
    var fanMaxKeyFormat = "F%dMx"            // maximum RPM
    var fanValueTypes = ["flt", "fpe2"]      // accepted SMC data types for RPM

    // IOHID thermal sensor name classification (Product property).
    // Entries are matched as prefixes; a leading "*" switches to contains.
    var cpuTempNamePatterns = ["PMU tdie", "PMU tdev", "pACC MTR Temp", "eACC MTR Temp", "*CPU*"]
    var gpuTempNamePatterns = ["GPU MTR Temp Sensor", "*GPU*", "PMU2 tdie", "PMU2 tdev"]
    var tempExcludeNamePatterns = ["NAND"]   // skip entirely (storage, not silicon)
    var tempMinCelsius = 0.0
    var tempMaxCelsius = 110.0

    // IOReport "Energy Model" rail classification (prefix/exact matching).
    var powerGPUChannelName = "GPU Energy"   // exact channel name
    var powerCPUSuffix = "CPU Energy"        // channels ending with this
    var powerCPUClusterPrefixes = ["EACC", "PACC"] // DIE_<d>_<cluster>_CPU aggregates
    var powerANEPrefix = "ANE"
    var powerRAMPrefix = "DRAM"
    var powerDCSPrefix = "DCS"
    var powerGPUSRAMPrefix = "GPU SRAM"

    // AGXAccelerator "PerformanceStatistics" keys for GPU memory.
    var gpuMemAllocKey = "Alloc system memory"
    var gpuMemInUseKey = "In use system memory"
}

// MARK: - Widgets

struct WidgetConfig: Codable, Equatable {
    var id: String
    var title: String
    var visible: Bool
}

enum WidgetCatalog {
    /// Canonical widget order/ids. Settings reference these; unknown ids in
    /// an imported file are ignored, missing ones are appended by the store.
    static let all: [(id: String, title: String)] = [
        ("system", "System"),
        ("cpu", "CPU"),
        ("memory", "Memory"),
        ("gpu", "GPU"),
        ("temps", "Temperatures"),
        ("fans", "Fans"),
        ("power", "Power"),
        ("disks", "Disks"),
        ("network", "Network"),
        ("processes", "Processes"),
    ]

    static func defaultWidgets() -> [WidgetConfig] {
        all.map { WidgetConfig(id: $0.id, title: $0.title, visible: true) }
    }

    static func title(for id: String) -> String {
        all.first(where: { $0.id == id })?.title ?? id
    }
}

// MARK: - Settings document

struct MonitorSettings: Codable, Equatable {
    var schemaVersion = 1
    /// "system" | "dark" | "light"
    var appearance = "system"
    var refreshInterval: Double = 1.0
    var sensors = SensorConfig()
    var widgets = WidgetCatalog.defaultWidgets()

    static let defaultSettings = MonitorSettings()

    /// Drop unknown widget ids, append catalog widgets missing from the list.
    mutating func reconcileWidgets() {
        var known = Set(WidgetCatalog.all.map(\.id))
        widgets = widgets.filter { known.contains($0.id) }
        known.subtract(widgets.map(\.id))
        for entry in WidgetCatalog.all where known.contains(entry.id) {
            widgets.append(WidgetConfig(id: entry.id, title: entry.title, visible: true))
        }
        // Preserve catalog order.
        let order = Dictionary(uniqueKeysWithValues: WidgetCatalog.all.enumerated().map { ($0.element.id, $0.offset) })
        widgets.sort { (order[$0.id] ?? 999) < (order[$1.id] ?? 999) }
    }

    mutating func sanitize() {
        if !["system", "dark", "light"].contains(appearance) { appearance = "system" }
        refreshInterval = min(max(refreshInterval, 0.2), 30.0)
        reconcileWidgets()
    }
}

extension Notification.Name {
    /// Posted after settings are saved. UserInfo: ["widgets": Bool] whether
    /// the widget list changed (host should rebuild), ["interval": Bool].
    static let settingsDidChange = Notification.Name("MacNativeMonitorSettingsDidChange")
}

// MARK: - Store

/// Thread-safe settings store. Persists to
/// ~/Library/Application Support/MacNativeMonitor/settings.json.
/// Samplers read `settings` per tick (live config changes take effect on the
/// next sample); the UI observes `.settingsDidChange`.
final class SettingsStore {
    static let shared = SettingsStore()

    let fileURL: URL

    private let lock = NSLock()
    private var _settings = MonitorSettings.defaultSettings

    var settings: MonitorSettings {
        lock.lock(); defer { lock.unlock() }
        return _settings
    }

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.fileURL = base.appendingPathComponent("MacNativeMonitor/settings.json")
        }
        load()
    }

    // MARK: persistence

    func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        if let decoded = try? JSONDecoder().decode(MonitorSettings.self, from: data) {
            var s = decoded
            s.sanitize()
            lock.lock(); _settings = s; lock.unlock()
        }
        // Corrupt/unknown file: keep defaults, do not overwrite until saved.
    }

    @discardableResult
    func save(postNotification: Bool = true, widgetsChanged: Bool = false, intervalChanged: Bool = false) -> Bool {
        let snapshot = settings
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return false }
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            return false
        }
        if postNotification {
            var info: [String: Any] = [:]
            if widgetsChanged { info["widgets"] = true }
            if intervalChanged { info["interval"] = true }
            NotificationCenter.default.post(name: .settingsDidChange, object: self, userInfo: info.isEmpty ? nil : info)
        }
        return true
    }

    /// Mutate under lock, then save + notify.
    func update(_ mutate: (inout MonitorSettings) -> Void,
                widgetsChanged: Bool = false, intervalChanged: Bool = false) {
        lock.lock()
        mutate(&_settings)
        _settings.sanitize()
        lock.unlock()
        save(postNotification: true, widgetsChanged: widgetsChanged, intervalChanged: intervalChanged)
    }

    // MARK: export / import

    static func exportJSON(_ settings: MonitorSettings) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(settings)
    }

    static func importJSON(_ data: Data) throws -> MonitorSettings {
        var s = try JSONDecoder().decode(MonitorSettings.self, from: data)
        s.sanitize()
        return s
    }
}

// MARK: - Appearance

enum AppearanceMode {
    case system, dark, light

    var rawValue: String {
        switch self { case .system: return "system"; case .dark: return "dark"; case .light: return "light" }
    }

    init(rawValue: String) {
        switch rawValue {
        case "dark": self = .dark
        case "light": self = .light
        default: self = .system
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        case .system: return nil
        }
    }

    func apply() {
        NSApp.appearance = nsAppearance
    }
}