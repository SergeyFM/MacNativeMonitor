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
    /// Names skipped entirely. (v0.5: "NAND" moved out to ssdTempNamePatterns —
    /// storage temperature now has a dedicated indicator; the exclude list is
    /// for sensors that should appear nowhere.)
    var tempExcludeNamePatterns: [String] = []
    /// v0.5: captured as the SSD temperature reading (shown on the Disks
    /// card) instead of an anonymous "other" sensor.
    var ssdTempNamePatterns = ["NAND"]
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
    /// v0.5: SMC key for wall/adapter input power (flt). PDTR is the standard
    /// Apple-Silicon power-in key (macmon/exelban); PSTR is a mirror of it.
    var powerWallSMCKey = "PDTR"

    // AGXAccelerator "PerformanceStatistics" keys.
    var gpuMemAllocKey = "Alloc system memory"
    var gpuMemInUseKey = "In use system memory"
    /// GPU busy percentage key (v0.3). Optional so v0.2 settings files
    /// (which lack the key) decode cleanly; nil means "use the default".
    var gpuUtilKey: String? = "Device Utilization %"

    enum CodingKeys: String, CodingKey {
        case fanCountKey, fanSpeedKeyFormat, fanMinKeyFormat, fanMaxKeyFormat, fanValueTypes
        case cpuTempNamePatterns, gpuTempNamePatterns, tempExcludeNamePatterns
        case ssdTempNamePatterns, tempMinCelsius, tempMaxCelsius
        case powerGPUChannelName, powerCPUSuffix, powerCPUClusterPrefixes
        case powerANEPrefix, powerRAMPrefix, powerDCSPrefix, powerGPUSRAMPrefix
        case powerWallSMCKey
        case gpuMemAllocKey, gpuMemInUseKey, gpuUtilKey
    }

    // Explicit no-arg init: the custom Codable init(from:) below suppresses
    // the synthesized memberwise one (same pattern as MonitorSettings).
    init() {}

    /// Tolerant decode: settings files written by older app versions lack
    /// keys added since (gpuUtilKey in v0.3, ssdTempNamePatterns /
    /// powerWallSMCKey in v0.5). A missing key falls back to the current
    /// default instead of failing the whole file — synthesized Codable
    /// decoding would throw keyNotFound even for properties with defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SensorConfig()   // current defaults; never duplicates literals
        fanCountKey = try c.decodeIfPresent(String.self, forKey: .fanCountKey) ?? d.fanCountKey
        fanSpeedKeyFormat = try c.decodeIfPresent(String.self, forKey: .fanSpeedKeyFormat) ?? d.fanSpeedKeyFormat
        fanMinKeyFormat = try c.decodeIfPresent(String.self, forKey: .fanMinKeyFormat) ?? d.fanMinKeyFormat
        fanMaxKeyFormat = try c.decodeIfPresent(String.self, forKey: .fanMaxKeyFormat) ?? d.fanMaxKeyFormat
        fanValueTypes = try c.decodeIfPresent([String].self, forKey: .fanValueTypes) ?? d.fanValueTypes
        cpuTempNamePatterns = try c.decodeIfPresent([String].self, forKey: .cpuTempNamePatterns) ?? d.cpuTempNamePatterns
        gpuTempNamePatterns = try c.decodeIfPresent([String].self, forKey: .gpuTempNamePatterns) ?? d.gpuTempNamePatterns
        tempExcludeNamePatterns = try c.decodeIfPresent([String].self, forKey: .tempExcludeNamePatterns) ?? d.tempExcludeNamePatterns
        ssdTempNamePatterns = try c.decodeIfPresent([String].self, forKey: .ssdTempNamePatterns) ?? d.ssdTempNamePatterns
        tempMinCelsius = try c.decodeIfPresent(Double.self, forKey: .tempMinCelsius) ?? d.tempMinCelsius
        tempMaxCelsius = try c.decodeIfPresent(Double.self, forKey: .tempMaxCelsius) ?? d.tempMaxCelsius
        powerGPUChannelName = try c.decodeIfPresent(String.self, forKey: .powerGPUChannelName) ?? d.powerGPUChannelName
        powerCPUSuffix = try c.decodeIfPresent(String.self, forKey: .powerCPUSuffix) ?? d.powerCPUSuffix
        powerCPUClusterPrefixes = try c.decodeIfPresent([String].self, forKey: .powerCPUClusterPrefixes) ?? d.powerCPUClusterPrefixes
        powerANEPrefix = try c.decodeIfPresent(String.self, forKey: .powerANEPrefix) ?? d.powerANEPrefix
        powerRAMPrefix = try c.decodeIfPresent(String.self, forKey: .powerRAMPrefix) ?? d.powerRAMPrefix
        powerDCSPrefix = try c.decodeIfPresent(String.self, forKey: .powerDCSPrefix) ?? d.powerDCSPrefix
        powerGPUSRAMPrefix = try c.decodeIfPresent(String.self, forKey: .powerGPUSRAMPrefix) ?? d.powerGPUSRAMPrefix
        powerWallSMCKey = try c.decodeIfPresent(String.self, forKey: .powerWallSMCKey) ?? d.powerWallSMCKey
        gpuMemAllocKey = try c.decodeIfPresent(String.self, forKey: .gpuMemAllocKey) ?? d.gpuMemAllocKey
        gpuMemInUseKey = try c.decodeIfPresent(String.self, forKey: .gpuMemInUseKey) ?? d.gpuMemInUseKey
        gpuUtilKey = try c.decodeIfPresent(String.self, forKey: .gpuUtilKey)   // nil → consumer default
    }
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
    /// `menuBarCapable` is false for widgets that cannot be represented in
    /// the menu bar at all (the System summary, the Processes list) — the
    /// Settings form hides their "Status bar" checkbox entirely (v0.5).
    static let all: [(id: String, title: String, menuBarDefault: Bool, menuBarCapable: Bool)] = [
        ("system", "System", false, false),
        ("cpu", "CPU", true, true),
        ("memory", "Memory", true, true),
        ("gpu", "GPU", false, true),
        ("temps", "Temperatures", true, true),
        ("fans", "Fans", false, true),
        ("power", "Power", true, true),
        ("bandwidth", "Memory Bandwidth", false, true),
        ("disks", "Disks", false, true),
        ("network", "Network", false, true),
        ("processes", "Processes", false, false),
    ]

    static func isMenuBarCapable(_ id: String) -> Bool {
        all.first(where: { $0.id == id })?.menuBarCapable ?? false
    }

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
    static let currentSchemaVersion = 4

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
        ("3 hours", 10800), ("6 hours", 21600),   // v0.7
    ]
    static let minGraphWindow = 15.0
    static let maxGraphWindow = 21600.0   // v0.7: history always keeps up to 6 h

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
    /// v0.6: ORDER IS USER DATA — the Settings drag-reorder writes it and the
    /// main window + status bar follow it, so reconcile must NOT re-sort into
    /// catalog order anymore: it only drops unknown ids and appends ids that
    /// are new in the catalog at the end.
    mutating func reconcileWidgets() {
        var known = Set(WidgetCatalog.all.map(\.id))
        widgets = widgets.filter { known.contains($0.id) }
        known.subtract(widgets.map(\.id))
        for entry in WidgetCatalog.all where known.contains(entry.id) {
            widgets.append(WidgetConfig(id: entry.id, title: entry.title, visible: true,
                                        menuBar: entry.menuBarDefault))
        }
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
    /// v0.5: the last PERSISTED snapshot. The live settings carry unsaved
    /// edits — every Settings form control applies to the live copy
    /// immediately (graphs/samplers follow on the next tick), but nothing
    /// touches disk until the Save button moves `update`/`commit` forward.
    /// `savedSettings` lets the form tell "changed but unsaved" from clean.
    private var _saved = MonitorSettings.defaultSettings

    var settings: MonitorSettings {
        lock.lock(); defer { lock.unlock() }
        return _settings
    }

    /// The last state that was written to (or loaded from) disk.
    var savedSettings: MonitorSettings {
        lock.lock(); defer { lock.unlock() }
        return _saved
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
            lock.lock(); _settings = s; _saved = s; lock.unlock()
        }
        // Corrupt/unknown file: keep defaults, do not overwrite until saved.
    }

    private func postChange(widgetsChanged: Bool, intervalChanged: Bool, menuBarChanged: Bool) {
        var info: [String: Any] = [:]
        if widgetsChanged { info["widgets"] = true }
        if intervalChanged { info["interval"] = true }
        if menuBarChanged { info["menuBar"] = true }
        NotificationCenter.default.post(name: .settingsDidChange, object: self,
                                        userInfo: info.isEmpty ? nil : info)
    }

    private func writeSnapshot(_ snapshot: MonitorSettings) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return false }
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    func save(postNotification: Bool = true, widgetsChanged: Bool = false,
              intervalChanged: Bool = false, menuBarChanged: Bool = false) -> Bool {
        let snapshot = settings
        guard writeSnapshot(snapshot) else { return false }
        if postNotification {
            postChange(widgetsChanged: widgetsChanged, intervalChanged: intervalChanged,
                       menuBarChanged: menuBarChanged)
        }
        return true
    }

    /// v0.5: immediate-effect edit — mutate the LIVE settings and notify
    /// observers (the UI/sampler follow at once), but write NOTHING to disk.
    /// Persistence stays with the Save button (`update`). Used by every
    /// Settings form control.
    func apply(_ mutate: (inout MonitorSettings) -> Void,
               widgetsChanged: Bool = false, intervalChanged: Bool = false,
               menuBarChanged: Bool = false) {
        lock.lock()
        mutate(&_settings)
        _settings.sanitize()
        lock.unlock()
        postChange(widgetsChanged: widgetsChanged, intervalChanged: intervalChanged,
                   menuBarChanged: menuBarChanged)
    }

    /// Mutate under lock, then persist + notify. Explicit persist-now actions
    /// (Save, Import, Reset, appearance toolbar): the saved baseline moves
    /// with the live settings.
    func update(_ mutate: (inout MonitorSettings) -> Void,
                widgetsChanged: Bool = false, intervalChanged: Bool = false,
                menuBarChanged: Bool = false) {
        lock.lock()
        mutate(&_settings)
        _settings.sanitize()
        _saved = _settings
        let snapshot = _settings
        lock.unlock()
        if writeSnapshot(snapshot) {
            postChange(widgetsChanged: widgetsChanged, intervalChanged: intervalChanged,
                       menuBarChanged: menuBarChanged)
        }
    }

    /// v0.5: throw away unsaved edits — restore the live settings to the last
    /// persisted snapshot and notify (full rebuild), so after "Discard" on
    /// close the running app and the file agree again.
    func discard() {
        lock.lock()
        _settings = _saved
        lock.unlock()
        postChange(widgetsChanged: true, intervalChanged: true, menuBarChanged: true)
    }

    /// Persist the main window's content size (v0.3). Called debounced from
    /// the window's resize delegate; no notification is posted — the window
    /// itself is the only reader. v0.5: writes the SAVED baseline (with the
    /// new size) so an open settings draft is never leaked to disk.
    func saveWindowSize(width: Double, height: Double) {
        lock.lock()
        _settings.windowWidth = min(max(width, MonitorSettings.minWindowWidth), MonitorSettings.maxWindowWidth)
        _settings.windowHeight = min(max(height, MonitorSettings.minWindowHeight), MonitorSettings.maxWindowHeight)
        _saved.windowWidth = _settings.windowWidth
        _saved.windowHeight = _settings.windowHeight
        let snapshot = _saved
        lock.unlock()
        _ = writeSnapshot(snapshot)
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