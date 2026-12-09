import Foundation
import AppKit

// MARK: - Configurable sensor model
//
// Everything model-specific lives here so the app can be pointed at a
// different Mac (Intel vs Apple Silicon, different fan/temp key naming)
// without a rebuild. Values are user-editable in Settings and travel with
// the exported settings JSON.
//
// Decoding is deliberately forgiving (optional fields / decodeIfPresent)
// so settings files written by older app versions keep loading: a missing
// key falls back to the default instead of discarding the whole file.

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

    // AGXAccelerator "PerformanceStatistics" keys.
    var gpuMemAllocKey = "Alloc system memory"
    var gpuMemInUseKey = "In use system memory"
    /// GPU busy percentage key (v0.3). Optional so v0.2 settings files
    /// (which lack the key) decode cleanly; nil means "use the default".
    var gpuUtilKey: String? = "Device Utilization %"
}

// MARK: - Widgets

struct WidgetConfig: Codable, Equatable {
    var id: String
    var title: String
    var visible: Bool
    /// v0.3: show this metric in the menu-bar status line.
    var menuBar: Bool

    enum CodingKeys: String, CodingKey { case id, title, visible, menuBar }

    init(id: String, title: String, visible: Bool, menuBar: Bool = false) {
        self.id = id
        self.title = title
        self.visible = visible
        self.menuBar = menuBar
    }

    // Tolerant decode: v0.2 files have no `menuBar` key — fall back to the
    // catalog default for that widget instead of failing the whole file.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        visible = try c.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        menuBar = try c.decodeIfPresent(Bool.self, forKey: .menuBar) ?? WidgetCatalog.defaultMenuBar(for: id)
    }
}

enum WidgetCatalog {
    /// Canonical widget order/ids. Settings reference these; unknown ids in
    /// an imported file are ignored, missing ones are appended by the store.
    /// `menuBarDefault` is the initial value of the status-line checkbox.
    static let all: [(id: String, title: String, menuBarDefault: Bool)] = [
        ("system", "System", false),
        ("cpu", "CPU", true),
        ("memory", "Memory", true),
        ("gpu", "GPU", false),
        ("temps", "Temperatures", true),
        ("fans", "Fans", false),
        ("power", "Power", true),
        ("disks", "Disks", false),
        ("network", "Network", false),
        ("processes", "Processes", false),
    ]

    static func defaultWidgets() -> [WidgetConfig] {
        all.map { WidgetConfig(id: $0.id, title: $0.title, visible: true, menuBar: $0.menuBarDefault) }
    }

    static func title(for id: String) -> String {
        all.first(where: { $0.id == id })?.title ?? id
    }

    static func defaultMenuBar(for id: String) -> Bool {
        all.first(where: { $0.id == id })?.menuBarDefault ?? false
    }
}

// MARK: - Settings document

struct MonitorSettings: Codable, Equatable {
    static let currentSchemaVersion = 3

    var schemaVersion = MonitorSettings.currentSchemaVersion
    /// "system" | "dark" | "light"
    var appearance = "system"
    var refreshInterval: Double = 1.0
    /// v0.4: time window (seconds) every graph displays. The dropdown in
    /// Settings → General writes this; all charts read it live.
    var graphWindowSeconds: Double = 120
    var sensors = SensorConfig()
    var widgets = WidgetCatalog.defaultWidgets()
    /// v0.3: main window content size, persisted across launches.
    var windowWidth: Double = 460
    var windowHeight: Double = 760

    // Sanity bounds for the persisted window size (a 0×0 or 20000×20000
    // window helps nobody).
    static let minWindowWidth = 380.0
    static let minWindowHeight = 480.0
    static let maxWindowWidth = 10000.0
    static let maxWindowHeight = 10000.0

    static let defaultSettings = MonitorSettings()

    // Explicit no-arg init: the custom Codable init(from:) above suppresses
    // the synthesized memberwise one.
    init() {}

    enum CodingKeys: String, CodingKey {
        case schemaVersion, appearance, refreshInterval, graphWindowSeconds
        case sensors, widgets
        case windowWidth, windowHeight
    }

    /// v0.4: selectable graph timeframes (label, seconds). Persisted as
    /// `graphWindowSeconds`; unknown values snap to the nearest option.
    static let timeframeOptions: [(label: String, seconds: Double)] = [
        ("30 seconds", 30), ("1 minute", 60), ("2 minutes", 120), ("5 minutes", 300),
        ("15 minutes", 900), ("30 minutes", 1800), ("1 hour", 3600),
    ]
    static let minGraphWindow = 15.0
    static let maxGraphWindow = 3600.0

    // Tolerant decode so v0.2 files (no window size, no menuBar flags) load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? MonitorSettings.currentSchemaVersion
        appearance = try c.decodeIfPresent(String.self, forKey: .appearance) ?? "system"
        refreshInterval = try c.decodeIfPresent(Double.self, forKey: .refreshInterval) ?? 1.0
        graphWindowSeconds = try c.decodeIfPresent(Double.self, forKey: .graphWindowSeconds) ?? 120
        sensors = try c.decodeIfPresent(SensorConfig.self, forKey: .sensors) ?? SensorConfig()
        widgets = try c.decodeIfPresent([WidgetConfig].self, forKey: .widgets) ?? WidgetCatalog.defaultWidgets()
        windowWidth = try c.decodeIfPresent(Double.self, forKey: .windowWidth) ?? 460
        windowHeight = try c.decodeIfPresent(Double.self, forKey: .windowHeight) ?? 760
    }

    /// Drop unknown widget ids, append catalog widgets missing from the list.
    mutating func reconcileWidgets() {
        var known = Set(WidgetCatalog.all.map(\.id))
        widgets = widgets.filter { known.contains($0.id) }
        known.subtract(widgets.map(\.id))
        for entry in WidgetCatalog.all where known.contains(entry.id) {
            widgets.append(WidgetConfig(id: entry.id, title: entry.title, visible: true,
                                        menuBar: entry.menuBarDefault))
        }
        // Preserve catalog order.
        let order = Dictionary(uniqueKeysWithValues: WidgetCatalog.all.enumerated().map { ($0.element.id, $0.offset) })
        widgets.sort { (order[$0.id] ?? 999) < (order[$1.id] ?? 999) }
    }

    mutating func sanitize() {
        if !["system", "dark", "light"].contains(appearance) { appearance = "system" }
        refreshInterval = min(max(refreshInterval, 0.2), 30.0)
        graphWindowSeconds = min(max(graphWindowSeconds, MonitorSettings.minGraphWindow), MonitorSettings.maxGraphWindow)
        windowWidth = min(max(windowWidth, MonitorSettings.minWindowWidth), MonitorSettings.maxWindowWidth)
        windowHeight = min(max(windowHeight, MonitorSettings.minWindowHeight), MonitorSettings.maxWindowHeight)
        reconcileWidgets()
        if schemaVersion < MonitorSettings.currentSchemaVersion {
            schemaVersion = MonitorSettings.currentSchemaVersion
        }
    }
}

extension Notification.Name {
    /// Posted after settings are saved. UserInfo: ["widgets": Bool] whether
    /// the widget list changed (host should rebuild), ["interval": Bool],
    /// ["menuBar": Bool] whether a status-line checkbox flipped (host should
    /// refresh the menu-bar title only — no widget rebuild).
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
    func save(postNotification: Bool = true, widgetsChanged: Bool = false,
              intervalChanged: Bool = false, menuBarChanged: Bool = false) -> Bool {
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
            if menuBarChanged { info["menuBar"] = true }
            NotificationCenter.default.post(name: .settingsDidChange, object: self, userInfo: info.isEmpty ? nil : info)
        }
        return true
    }

    /// Mutate under lock, then save + notify.
    func update(_ mutate: (inout MonitorSettings) -> Void,
                widgetsChanged: Bool = false, intervalChanged: Bool = false,
                menuBarChanged: Bool = false) {
        lock.lock()
        mutate(&_settings)
        _settings.sanitize()
        lock.unlock()
        save(postNotification: true, widgetsChanged: widgetsChanged,
             intervalChanged: intervalChanged, menuBarChanged: menuBarChanged)
    }

    /// Persist the main window's content size (v0.3). Called debounced from
    /// the window's resize delegate; no notification is posted — the window
    /// itself is the only reader.
    func saveWindowSize(width: Double, height: Double) {
        lock.lock()
        _settings.windowWidth = min(max(width, MonitorSettings.minWindowWidth), MonitorSettings.maxWindowWidth)
        _settings.windowHeight = min(max(height, MonitorSettings.minWindowHeight), MonitorSettings.maxWindowHeight)
        lock.unlock()
        save(postNotification: false)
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