import AppKit
import UniformTypeIdentifiers

// Settings window: appearance, refresh interval, widget visibility, and the
// full sensor model (SMC keys, IOHID temp patterns, IOReport rail names,
// AGX memory keys) — everything needed to point the app at another Mac.
// Export/import moves the whole configuration as one JSON file.
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private let store: SettingsStore
    private var appearanceControl: NSSegmentedControl!
    private var intervalField: NSTextField!
    /// v0.4: graph timeframe dropdown — one value, every graph reads it.
    private var timeframeControl: NSPopUpButton!
    /// v0.16k: bucket-averaging toggle for long timeframes.
    private var graphAvgCheck: NSButton!
    /// v0.16l: plot padding field + smooth-graphs toggle.
    private var graphPaddingField: NSTextField!
    private var smoothGraphsCheck: NSButton!
    private var headDotCheck: NSButton!
    /// v0.16: status-bar rolling-average window dropdown.
    private var smoothControl: NSPopUpButton!
    private var widgetChecks: [String: NSButton] = [:]
    /// v0.3: per-widget "show in menu-bar status line" checkbox.
    private var menuBarChecks: [String: NSButton] = [:]
    /// v0.6: draggable widget rows — drag a row up/down to reorder; the main
    /// window and the status bar follow the new order (saved with Save).
    private var widgetRows: [String: WidgetRowView] = [:]
    /// v0.16d: per-widget gray brief-description label on the settings row —
    /// refreshed in place when the ⓘ editor saves a new brief.
    private var briefLabels: [String: NSTextField] = [:]
    /// Throttle for live order commits during a drag (the drop commit always goes through).
    private var lastOrderCommit = Date.distantPast
    private var stringFields: [String: NSTextField] = [:]   // SensorConfig key path string → field
    private var listFields: [String: NSTextField] = [:]
    private var doubleFields: [String: NSTextField] = [:]
    private var settingsWindowObserver: Any?
    /// v0.5: unsaved-changes tracking — the last PERSISTED settings snapshot,
    /// so the close prompt knows whether anything differs from what is on disk.
    private var lastSaved: MonitorSettings?
    private var allowClose = false

    init(store: SettingsStore = .shared) {
        self.store = store
        let window = NSWindow(
            // v0.7: taller default so the full form (incl. the Save/Export
            // row) fits without scrolling, and user-resizable — the scroll
            // view adapts to any size.
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "Mac Native Monitor — Settings"
        super.init(window: window)
        window.delegate = self
        buildForm()
        loadValues()
        markClean()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: form construction

    private func buildForm() {
        guard let window else { return }
        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .width
        content.spacing = 10
        // v0.5: top/bottom padding only. The left/right margins come from
        // forceWidths(hInset:) below — edgeInsets' left/right would be
        // bypassed by those explicit edge pins anyway.
        content.edgeInsets = NSEdgeInsets(top: 16, left: 0, bottom: 16, right: 0)
        content.translatesAutoresizingMaskIntoConstraints = false

        // --- General ---
        content.addArrangedSubview(groupLabel("General"))
        let appearanceRow = NSStackView()
        appearanceRow.orientation = .horizontal
        appearanceRow.spacing = 8
        let appLabel = fieldLabel("Appearance:")
        appLabel.widthAnchor.constraint(equalToConstant: 170).isActive = true
        appearanceControl = NSSegmentedControl(
            labels: ["System", "Dark", "Light"],
            trackingMode: .selectOne, target: self, action: #selector(appearanceChanged(_:)))
        appearanceRow.addArrangedSubview(appLabel)
        appearanceRow.addArrangedSubview(appearanceControl)
        content.addArrangedSubview(appearanceRow)

        let intervalRow = NSStackView()
        intervalRow.orientation = .horizontal
        intervalRow.spacing = 8
        let intLabel = fieldLabel("Refresh interval (s):")
        intLabel.widthAnchor.constraint(equalToConstant: 170).isActive = true
        intervalField = NSTextField(string: "1.0")
        intervalField.widthAnchor.constraint(equalToConstant: 90).isActive = true
        // v0.4: applies as soon as the field is committed (Enter / focus loss).
        intervalField.target = self
        intervalField.action = #selector(intervalFieldChanged)
        intervalRow.addArrangedSubview(intLabel)
        intervalRow.addArrangedSubview(intervalField)
        intervalRow.addArrangedSubview(hintLabel("0.2 – 30"))
        content.addArrangedSubview(intervalRow)

        // v0.4: graph timeframe dropdown — one value, every graph reads it.
        let timeframeRow = NSStackView()
        timeframeRow.orientation = .horizontal
        timeframeRow.spacing = 8
        let tfLabel = fieldLabel("Graph timeframe:")
        tfLabel.widthAnchor.constraint(equalToConstant: 170).isActive = true
        timeframeControl = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 140, height: 24), pullsDown: false)
        for opt in MonitorSettings.timeframeOptions {
            timeframeControl.addItem(withTitle: opt.label)
        }
        timeframeControl.target = self
        timeframeControl.action = #selector(timeframeChanged(_:))
        timeframeRow.addArrangedSubview(tfLabel)
        timeframeRow.addArrangedSubview(timeframeControl)
        timeframeRow.addArrangedSubview(hintLabel("applies to every graph"))
        content.addArrangedSubview(timeframeRow)

        // v0.16: status-bar rolling-average window — smooths the menu-bar
        // values; Off shows raw samples.
        let smoothRow = NSStackView()
        smoothRow.orientation = .horizontal
        smoothRow.spacing = 8
        let smLabel = fieldLabel("Status smoothing (s):")
        smLabel.widthAnchor.constraint(equalToConstant: 170).isActive = true
        smoothControl = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 140, height: 24), pullsDown: false)
        for opt in MonitorSettings.smoothOptions {
            smoothControl.addItem(withTitle: opt.label)
        }
        smoothControl.target = self
        smoothControl.action = #selector(smoothChanged(_:))
        smoothRow.addArrangedSubview(smLabel)
        smoothRow.addArrangedSubview(smoothControl)
        smoothRow.addArrangedSubview(hintLabel("rolling average for menu-bar values"))
        content.addArrangedSubview(smoothRow)

        // v0.16k: bucket-average series points on long timeframes — without
        // it a 3 h / 6 h window draws every raw sample and degenerates into
        // a noise band. On by default; applies at once like the dropdowns.
        let avgRow = NSStackView()
        avgRow.orientation = .horizontal
        avgRow.spacing = 8
        let avgLabel = fieldLabel("Long-timeframe points:")
        avgLabel.widthAnchor.constraint(equalToConstant: 170).isActive = true
        graphAvgCheck = NSButton(checkboxWithTitle: "Average points",
                                 target: self, action: #selector(graphAvgChanged(_:)))
        avgRow.addArrangedSubview(avgLabel)
        avgRow.addArrangedSubview(graphAvgCheck)
        avgRow.addArrangedSubview(hintLabel("bucket-average so long timeframes stay readable"))
        content.addArrangedSubview(avgRow)

        // v0.16l: extra padding around every plot (pt), applied at once.
        let padRow = NSStackView()
        padRow.orientation = .horizontal
        padRow.spacing = 8
        let padLabel = fieldLabel("Now clearance (pt):")
        padLabel.widthAnchor.constraint(equalToConstant: 170).isActive = true
        graphPaddingField = NSTextField(string: "40")
        graphPaddingField.widthAnchor.constraint(equalToConstant: 70).isActive = true
        graphPaddingField.target = self
        graphPaddingField.action = #selector(graphPaddingChanged)
        padRow.addArrangedSubview(padLabel)
        padRow.addArrangedSubview(graphPaddingField)
        padRow.addArrangedSubview(hintLabel("0…64 pt the \"now\" head stops short of the box border"))
        content.addArrangedSubview(padRow)

        let smoothRow2 = NSStackView()
        smoothRow2.orientation = .horizontal
        smoothRow2.spacing = 8
        let smoothLabel2 = fieldLabel("Smooth graphs:")
        smoothLabel2.widthAnchor.constraint(equalToConstant: 170).isActive = true
        smoothGraphsCheck = NSButton(checkboxWithTitle: "Smooth",
                                     target: self, action: #selector(smoothGraphsChanged(_:)))
        smoothRow2.addArrangedSubview(smoothLabel2)
        smoothRow2.addArrangedSubview(smoothGraphsCheck)
        smoothRow2.addArrangedSubview(hintLabel("off = stepped curve that moves per tick"))
        content.addArrangedSubview(smoothRow2)

        // v0.16r: bold dot at the newest actual sample.
        let dotRow = NSStackView()
        dotRow.orientation = .horizontal
        dotRow.spacing = 8
        let dotLabel = fieldLabel("Last-value dots:")
        dotLabel.widthAnchor.constraint(equalToConstant: 170).isActive = true
        headDotCheck = NSButton(checkboxWithTitle: "Show dot",
                                target: self, action: #selector(headDotsChanged(_:)))
        dotRow.addArrangedSubview(dotLabel)
        dotRow.addArrangedSubview(headDotCheck)
        dotRow.addArrangedSubview(hintLabel("bold dot marks the newest actual value"))
        content.addArrangedSubview(dotRow)

        // --- Widgets ---
        // Each widget gets two checkboxes (v0.3): visible in the main window,
        // and shown as a compact indicator in the menu-bar status line.
        content.addArrangedSubview(groupLabel("Widgets"))
        content.addArrangedSubview(hintLabel(
            "\"Visible\" shows the card in the main window · \"Status bar\" adds a compact\n" +
            "indicator for that metric to the menu-bar status line.\n" +
            "Drag a row (⠿ handle or row background) to reorder — the main window\n" +
            "and the status bar follow the new order.\n" +
            "The gray text on each row is the indicator's brief description.\n" +
            "ⓘ edits it (and the long description) — the brief shows as a\n" +
            "tooltip when you hover the indicator in the main window.", maxLines: 0))
        // v0.6: rows are draggable and built in the STORED order (what the
        // user last saved / Cancel reverted to), not catalog order.
        let catalogEntries = Dictionary(uniqueKeysWithValues: WidgetCatalog.all.map { ($0.id, $0) })
        var orderedEntries = store.settings.widgets.compactMap { catalogEntries[$0.id] }
        let storedIds = Set(orderedEntries.map { $0.id })
        orderedEntries += WidgetCatalog.all.filter { !storedIds.contains($0.id) }
        for entry in orderedEntries {
            let row = WidgetRowView()
            row.orientation = .horizontal
            row.spacing = 8
            row.widgetID = entry.id
            row.reorderBlock = { [weak self] ids, isFinal in
                self?.widgetOrderChanged(ids, isFinal: isFinal)
            }
            // v0.8: drag & drop is the ONLY reorder affordance — the row itself
            // is the drag handle (WidgetRowView), the ⠿ glyph just marks it.
            row.registerForDraggedTypes([WidgetRowView.dragType])
            let grip = NSTextField(labelWithString: "⠿")
            grip.font = NSFont.systemFont(ofSize: 11)
            grip.textColor = NSColor.tertiaryLabelColor
            row.gripView = grip
            row.addArrangedSubview(grip)
            let check = NSButton(checkboxWithTitle: entry.title, target: self,
                                 action: #selector(widgetCheckChanged(_:)))
            check.tag = 0
            check.identifier = NSUserInterfaceItemIdentifier(entry.id)
            widgetChecks[entry.id] = check
            // v0.10: ⓘ — small editor for this indicator's description, which
            // shows as a hover tooltip over its values in the main window.
            // WidgetRowView.hitTest lets buttons keep their own clicks, so
            // this doesn't fight the row drag.
            let infoImage = NSImage(systemSymbolName: "info.circle",
                                    accessibilityDescription: "Describe")
            infoImage?.size = NSSize(width: 13, height: 13)
            let infoButton = NSButton(image: infoImage ?? NSImage(),
                                      target: self, action: #selector(editDescription(_:)))
            infoButton.isBordered = false
            infoButton.contentTintColor = .secondaryLabelColor
            infoButton.toolTip = "Edit description…"
            infoButton.identifier = NSUserInterfaceItemIdentifier(entry.id)
            row.addArrangedSubview(check)
            row.addArrangedSubview(infoButton)
            // v0.16d: the brief description as a second visible field on the
            // row — gray one-liner between the ⓘ and the Status-bar checkbox.
            let briefLabel = NSTextField(labelWithString:
                (store.settings.widgets.first(where: { $0.id == entry.id })?.brief).map { !$0.isEmpty ? $0 : WidgetCatalog.defaultBrief(for: entry.id) } ?? WidgetCatalog.defaultBrief(for: entry.id))
            briefLabel.font = NSFont.systemFont(ofSize: 10)
            briefLabel.textColor = .tertiaryLabelColor
            briefLabel.lineBreakMode = .byTruncatingTail
            briefLabels[entry.id] = briefLabel
            row.addArrangedSubview(briefLabel)
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(spacer)
            // v0.5: only widgets that can actually be represented in the menu
            // bar get a "Status bar" checkbox (the System summary and the
            // Processes list cannot — no checkbox for them at all).
            if WidgetCatalog.isMenuBarCapable(entry.id) {
                let mb = NSButton(checkboxWithTitle: "Status bar", target: self,
                                  action: #selector(menuBarCheckChanged(_:)))
                mb.identifier = NSUserInterfaceItemIdentifier("menubar-" + entry.id)
                menuBarChecks[entry.id] = mb
                row.addArrangedSubview(mb)
            }
            content.addArrangedSubview(row)
            widgetRows[entry.id] = row
        }

        // --- Sensors ---
        content.addArrangedSubview(groupLabel("Sensor model (per Mac)"))
        content.addArrangedSubview(hintLabel(
            "SMC fan keys, IOHID temperature name patterns and IOReport rail names.\n" +
            "Adjust these to run the app on a different Mac model."))
        addStringRow(content, "Fan count key:", \.fanCountKey)
        addStringRow(content, "Fan speed key:", \.fanSpeedKeyFormat, hint: "F%dAc")
        addStringRow(content, "Fan min key:", \.fanMinKeyFormat, hint: "F%dMn")
        addStringRow(content, "Fan max key:", \.fanMaxKeyFormat, hint: "F%dMx")
        addListRow(content, "Fan value types:", \.fanValueTypes, hint: "flt,fpe2")
        addListRow(content, "CPU temp patterns:", \.cpuTempNamePatterns, hint: "* = substring")
        addListRow(content, "GPU temp patterns:", \.gpuTempNamePatterns)
        addListRow(content, "Temp exclude:", \.tempExcludeNamePatterns)
        addListRow(content, "SSD temp patterns:", \.ssdTempNamePatterns, hint: "NAND")
        let rangeRow = NSStackView()
        rangeRow.orientation = .horizontal
        rangeRow.spacing = 8
        let rangeLabel = fieldLabel("Temp range °C:")
        rangeLabel.widthAnchor.constraint(equalToConstant: 170).isActive = true
        let minF = NSTextField(string: "0")
        minF.widthAnchor.constraint(equalToConstant: 70).isActive = true
        minF.delegate = self   // v0.5: commit on Enter / focus loss
        doubleFields[String(describing: \SensorConfig.tempMinCelsius)] = minF
        let maxF = NSTextField(string: "110")
        maxF.widthAnchor.constraint(equalToConstant: 70).isActive = true
        maxF.delegate = self
        doubleFields[String(describing: \SensorConfig.tempMaxCelsius)] = maxF
        rangeRow.addArrangedSubview(rangeLabel)
        rangeRow.addArrangedSubview(minF)
        rangeRow.addArrangedSubview(hintLabel("to"))
        rangeRow.addArrangedSubview(maxF)
        content.addArrangedSubview(rangeRow)
        addStringRow(content, "Power GPU channel:", \.powerGPUChannelName)
        addStringRow(content, "Power CPU suffix:", \.powerCPUSuffix)
        addListRow(content, "CPU cluster prefixes:", \.powerCPUClusterPrefixes)
        addStringRow(content, "ANE prefix:", \.powerANEPrefix)
        addStringRow(content, "DRAM prefix:", \.powerRAMPrefix)
        addStringRow(content, "DCS prefix:", \.powerDCSPrefix)
        addStringRow(content, "GPU SRAM prefix:", \.powerGPUSRAMPrefix)
        addStringRow(content, "Wall power SMC key:", \.powerWallSMCKey, hint: "PDTR")
        addStringRow(content, "GPU mem alloc key:", \.gpuMemAllocKey)
        addStringRow(content, "GPU mem in-use key:", \.gpuMemInUseKey)
        addOptionalStringRow(content, "GPU utilization key:", "gpuUtilKey",
                             hint: "default \"Device Utilization %\"")
        // v0.12: DVFS table keys on the AppleARMIODevice pmgr node.
        addStringRow(content, "P-cluster DVFS key:", \.freqPTableProperty,
                     hint: "voltage-states5-sram")
        addStringRow(content, "E-cluster DVFS key:", \.freqETableProperty,
                     hint: "voltage-states1-sram")
        addStringRow(content, "M-cluster DVFS key:", \.freqMTableProperty,
                     hint: "empty = acc-clusters")
        addStringRow(content, "GPU DVFS key:", \.freqGPUTableProperty,
                     hint: "voltage-states9")

        // --- Buttons ---
        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        let exportBtn = NSButton(title: "Export…", target: self, action: #selector(exportSettings))
        let importBtn = NSButton(title: "Import…", target: self, action: #selector(importSettings))
        let resetBtn = NSButton(title: "Reset to defaults", target: self, action: #selector(resetSettings))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let saveBtn = NSButton(title: "Save", target: self, action: #selector(saveAndApply))
        saveBtn.keyEquivalent = "\r"
        saveBtn.bezelStyle = .rounded
        saveBtn.controlSize = .large
        for b in [exportBtn, importBtn, resetBtn, spacer, saveBtn] { buttons.addArrangedSubview(b) }
        content.addArrangedSubview(buttons)

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = content
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
        ])
        content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        window.contentView = scroll
        // Stretch rows to full width so the "Status bar" column right-aligns
        // (the spacer in each widget row absorbs the extra width). The 20pt
        // inset keeps content clear of the window edge (v0.5).
        WidgetUI.forceWidths(in: content, hInset: 20)
    }

    private func groupLabel(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 12, weight: .semibold)
        l.textColor = .secondaryLabelColor
        return l
    }

    private func fieldLabel(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.alignment = .right
        return l
    }

    private func hintLabel(_ text: String, maxLines: Int = 2) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 10)
        l.textColor = .tertiaryLabelColor
        l.maximumNumberOfLines = maxLines   // v0.7: 0 = unlimited (multi-line hints)
        l.usesSingleLineMode = false
        l.lineBreakMode = .byWordWrapping
        return l
    }

    private func addStringRow(_ parent: NSStackView, _ label: String,
                              _ kp: WritableKeyPath<SensorConfig, String>, hint: String? = nil) {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        let l = fieldLabel(label)
        l.widthAnchor.constraint(equalToConstant: 170).isActive = true
        let f = NSTextField(string: "")
        f.widthAnchor.constraint(equalToConstant: 300).isActive = true
        f.delegate = self   // v0.5: sensor edits commit on Enter / focus loss
        stringFields[String(describing: kp)] = f
        row.addArrangedSubview(l)
        row.addArrangedSubview(f)
        if let hint { row.addArrangedSubview(hintLabel(hint)) }
        parent.addArrangedSubview(row)
    }

    private func addListRow(_ parent: NSStackView, _ label: String,
                            _ kp: WritableKeyPath<SensorConfig, [String]>, hint: String? = nil) {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        let l = fieldLabel(label)
        l.widthAnchor.constraint(equalToConstant: 170).isActive = true
        let f = NSTextField(string: "")
        f.widthAnchor.constraint(equalToConstant: 300).isActive = true
        f.delegate = self   // v0.5: sensor edits commit on Enter / focus loss
        listFields[String(describing: kp)] = f
        row.addArrangedSubview(l)
        row.addArrangedSubview(f)
        if let hint { row.addArrangedSubview(hintLabel(hint)) }
        parent.addArrangedSubview(row)
    }

    /// Row for an optional SensorConfig string (v0.3: gpuUtilKey). The field
    /// is registered under a literal key instead of a key-path string.
    private func addOptionalStringRow(_ parent: NSStackView, _ label: String, _ key: String,
                                      hint: String? = nil) {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        let l = fieldLabel(label)
        l.widthAnchor.constraint(equalToConstant: 170).isActive = true
        let f = NSTextField(string: "")
        f.widthAnchor.constraint(equalToConstant: 300).isActive = true
        f.delegate = self   // v0.5: sensor edits commit on Enter / focus loss
        stringFields[key] = f
        row.addArrangedSubview(l)
        row.addArrangedSubview(f)
        if let hint { row.addArrangedSubview(hintLabel(hint)) }
        parent.addArrangedSubview(row)
    }

    // MARK: load / collect

    private func loadValues() {
        let s = store.settings
        appearanceControl.selectedSegment = ["system", "dark", "light"].firstIndex(of: s.appearance) ?? 0
        intervalField.stringValue = String(format: "%g", s.refreshInterval)
        // Timeframe dropdown: exact match when possible, closest otherwise.
        let tfIdx: Int
        if let exact = MonitorSettings.timeframeOptions.firstIndex(where: { $0.seconds == s.graphWindowSeconds }) {
            tfIdx = exact
        } else {
            tfIdx = MonitorSettings.timeframeOptions.enumerated().min(by: {
                abs($0.element.seconds - s.graphWindowSeconds) < abs($1.element.seconds - s.graphWindowSeconds)
            })?.offset ?? 1
        }
        timeframeControl.selectItem(at: tfIdx)
        // Smoothing dropdown: exact match when possible, closest otherwise.
        let smIdx: Int
        if let exact = MonitorSettings.smoothOptions.firstIndex(where: { $0.seconds == s.statusSmoothSeconds }) {
            smIdx = exact
        } else {
            smIdx = MonitorSettings.smoothOptions.enumerated().min(by: {
                abs($0.element.seconds - s.statusSmoothSeconds) < abs($1.element.seconds - s.statusSmoothSeconds)
            })?.offset ?? 1
        }
        smoothControl.selectItem(at: smIdx)
        graphAvgCheck.state = s.graphAvgPoints ? .on : .off
        graphPaddingField.stringValue = String(format: "%g", s.graphPadding)
        smoothGraphsCheck.state = s.smoothGraphs ? .on : .off
        headDotCheck.state = s.showHeadDots ? .on : .off
        for (id, check) in widgetChecks {
            check.state = s.widgets.first(where: { $0.id == id })?.visible ?? false ? .on : .off
        }
        for (id, check) in menuBarChecks {
            check.state = s.widgets.first(where: { $0.id == id })?.menuBar ?? false ? .on : .off
        }
        for (k, f) in stringFields {
            f.stringValue = stringValue(for: k, in: s.sensors)
        }
        for (k, f) in listFields {
            f.stringValue = (listValue(for: k, in: s.sensors) ?? []).joined(separator: ",")
        }
        for (k, f) in doubleFields {
            f.stringValue = String(format: "%g", doubleValue(for: k, in: s.sensors) ?? 0)
        }
        syncWidgetRowOrder()   // v0.6: form rows follow the (possibly reverted) order
    }

    // Key-path string → value bridges (keeps the form generic).
    private func stringValue(for key: String, in c: SensorConfig) -> String {
        switch key {
        case String(describing: \SensorConfig.fanCountKey): return c.fanCountKey
        case String(describing: \SensorConfig.fanSpeedKeyFormat): return c.fanSpeedKeyFormat
        case String(describing: \SensorConfig.fanMinKeyFormat): return c.fanMinKeyFormat
        case String(describing: \SensorConfig.fanMaxKeyFormat): return c.fanMaxKeyFormat
        case String(describing: \SensorConfig.powerGPUChannelName): return c.powerGPUChannelName
        case String(describing: \SensorConfig.powerCPUSuffix): return c.powerCPUSuffix
        case String(describing: \SensorConfig.powerANEPrefix): return c.powerANEPrefix
        case String(describing: \SensorConfig.powerRAMPrefix): return c.powerRAMPrefix
        case String(describing: \SensorConfig.powerDCSPrefix): return c.powerDCSPrefix
        case String(describing: \SensorConfig.powerGPUSRAMPrefix): return c.powerGPUSRAMPrefix
        case String(describing: \SensorConfig.powerWallSMCKey): return c.powerWallSMCKey
        case String(describing: \SensorConfig.gpuMemAllocKey): return c.gpuMemAllocKey
        case String(describing: \SensorConfig.gpuMemInUseKey): return c.gpuMemInUseKey
        case String(describing: \SensorConfig.freqPTableProperty): return c.freqPTableProperty
        case String(describing: \SensorConfig.freqETableProperty): return c.freqETableProperty
        case String(describing: \SensorConfig.freqMTableProperty): return c.freqMTableProperty
        case String(describing: \SensorConfig.freqGPUTableProperty): return c.freqGPUTableProperty
        case "gpuUtilKey": return c.gpuUtilKey ?? ""
        default: return ""
        }
    }

    private func listValue(for key: String, in c: SensorConfig) -> [String]? {
        switch key {
        case String(describing: \SensorConfig.fanValueTypes): return c.fanValueTypes
        case String(describing: \SensorConfig.cpuTempNamePatterns): return c.cpuTempNamePatterns
        case String(describing: \SensorConfig.gpuTempNamePatterns): return c.gpuTempNamePatterns
        case String(describing: \SensorConfig.tempExcludeNamePatterns): return c.tempExcludeNamePatterns
        case String(describing: \SensorConfig.powerCPUClusterPrefixes): return c.powerCPUClusterPrefixes
        default: return nil
        }
    }

    private func doubleValue(for key: String, in c: SensorConfig) -> Double? {
        switch key {
        case String(describing: \SensorConfig.tempMinCelsius): return c.tempMinCelsius
        case String(describing: \SensorConfig.tempMaxCelsius): return c.tempMaxCelsius
        default: return nil
        }
    }

    private func collect(into s: inout MonitorSettings) -> Bool {
        // v0.5: appearance is part of the draft — it applies immediately but
        // persists with Save, so it must be part of collect/compare.
        let segIdx = max(0, min(2, appearanceControl.selectedSegment))
        s.appearance = ["system", "dark", "light"][segIdx]
        guard let interval = Double(intervalField.stringValue.replacingOccurrences(of: ",", with: ".")),
              interval > 0 else { return false }
        s.refreshInterval = interval
        let tfIdx = max(0, min(timeframeControl.indexOfSelectedItem,
                               MonitorSettings.timeframeOptions.count - 1))
        s.graphWindowSeconds = MonitorSettings.timeframeOptions[tfIdx].seconds
        let smIdx = max(0, min(smoothControl.indexOfSelectedItem,
                               MonitorSettings.smoothOptions.count - 1))
        s.statusSmoothSeconds = MonitorSettings.smoothOptions[smIdx].seconds
        // v0.5: widgets without a "Status bar" checkbox (System, Processes)
        // keep their existing menuBar flag instead of silently clearing it.
        let prevMenuBar = Dictionary(uniqueKeysWithValues: s.widgets.map { ($0.id, $0.menuBar) })
        // v0.6: ORDER IS USER DATA — keep the stored order (the drag-reorder
        // writes it live), refresh each config from its checkboxes, then
        // append catalog widgets that aren't stored yet, in catalog order.
        var seenWidgetIds = Set<String>()
        var orderedWidgets: [WidgetConfig] = []
        for wc in s.widgets {
            seenWidgetIds.insert(wc.id)
            var cfg = wc
            if let cb = widgetChecks[wc.id] { cfg.visible = cb.state == .on }
            if WidgetCatalog.isMenuBarCapable(wc.id), let mb = menuBarChecks[wc.id] {
                cfg.menuBar = mb.state == .on
            }
            orderedWidgets.append(cfg)
        }
        for entry in WidgetCatalog.all where !seenWidgetIds.contains(entry.id) {
            orderedWidgets.append(WidgetConfig(id: entry.id, title: entry.title,
                         visible: widgetChecks[entry.id]?.state == .on,
                         menuBar: WidgetCatalog.isMenuBarCapable(entry.id)
                             ? (menuBarChecks[entry.id]?.state == .on)
                             : (prevMenuBar[entry.id] ?? false),
                         desc: entry.descDefault, brief: entry.briefDefault))
        }
        s.widgets = orderedWidgets
        for (k, f) in stringFields {
            switch k {
            case String(describing: \SensorConfig.fanCountKey): s.sensors.fanCountKey = f.stringValue
            case String(describing: \SensorConfig.fanSpeedKeyFormat): s.sensors.fanSpeedKeyFormat = f.stringValue
            case String(describing: \SensorConfig.fanMinKeyFormat): s.sensors.fanMinKeyFormat = f.stringValue
            case String(describing: \SensorConfig.fanMaxKeyFormat): s.sensors.fanMaxKeyFormat = f.stringValue
            case String(describing: \SensorConfig.powerGPUChannelName): s.sensors.powerGPUChannelName = f.stringValue
            case String(describing: \SensorConfig.powerCPUSuffix): s.sensors.powerCPUSuffix = f.stringValue
            case String(describing: \SensorConfig.powerANEPrefix): s.sensors.powerANEPrefix = f.stringValue
            case String(describing: \SensorConfig.powerRAMPrefix): s.sensors.powerRAMPrefix = f.stringValue
            case String(describing: \SensorConfig.powerDCSPrefix): s.sensors.powerDCSPrefix = f.stringValue
            case String(describing: \SensorConfig.powerGPUSRAMPrefix): s.sensors.powerGPUSRAMPrefix = f.stringValue
            case String(describing: \SensorConfig.powerWallSMCKey): s.sensors.powerWallSMCKey = f.stringValue
            case String(describing: \SensorConfig.gpuMemAllocKey): s.sensors.gpuMemAllocKey = f.stringValue
            case String(describing: \SensorConfig.gpuMemInUseKey): s.sensors.gpuMemInUseKey = f.stringValue
            case String(describing: \SensorConfig.freqPTableProperty): s.sensors.freqPTableProperty = f.stringValue
            case String(describing: \SensorConfig.freqETableProperty): s.sensors.freqETableProperty = f.stringValue
            case String(describing: \SensorConfig.freqMTableProperty): s.sensors.freqMTableProperty = f.stringValue
            case String(describing: \SensorConfig.freqGPUTableProperty): s.sensors.freqGPUTableProperty = f.stringValue
            case "gpuUtilKey":
                let v = f.stringValue.trimmingCharacters(in: .whitespaces)
                s.sensors.gpuUtilKey = v.isEmpty ? nil : v
            default: break
            }
        }
        for (k, f) in listFields {
            let items = f.stringValue.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }
            switch k {
            case String(describing: \SensorConfig.fanValueTypes): s.sensors.fanValueTypes = items
            case String(describing: \SensorConfig.cpuTempNamePatterns): s.sensors.cpuTempNamePatterns = items
            case String(describing: \SensorConfig.gpuTempNamePatterns): s.sensors.gpuTempNamePatterns = items
            case String(describing: \SensorConfig.tempExcludeNamePatterns): s.sensors.tempExcludeNamePatterns = items
            case String(describing: \SensorConfig.powerCPUClusterPrefixes): s.sensors.powerCPUClusterPrefixes = items
            default: break
            }
        }
        for (k, f) in doubleFields {
            guard let v = Double(f.stringValue) else { return false }
            switch k {
            case String(describing: \SensorConfig.tempMinCelsius): s.sensors.tempMinCelsius = v
            case String(describing: \SensorConfig.tempMaxCelsius): s.sensors.tempMaxCelsius = v
            default: break
            }
        }
        return true
    }

    // MARK: actions

    @objc private func appearanceChanged(_ sender: NSSegmentedControl) {
        let mode = ["system", "dark", "light"][sender.selectedSegment]
        AppearanceMode(rawValue: mode).apply()
        // v0.5: immediate effect on the live settings; persists with Save.
        store.apply({ $0.appearance = mode })
    }

    @objc private func saveAndApply() {
        // v0.5: start from the LIVE settings (they carry every immediate edit
        // plus the current window size) and let the form overwrite its fields.
        // No change flags: every control already applied AND notified — Save
        // only persists.
        var s = store.settings
        guard collect(into: &s) else {
            let a = NSAlert(error: NSError(domain: "Settings", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid refresh interval or temperature range."]))
            a.beginSheetModal(for: window!)
            return
        }
        s.sanitize()
        store.update({ $0 = s })
        markClean()
        close()
    }

    @objc private func exportSettings() {
        let panel = NSSavePanel()
        if #available(macOS 11.0, *) {
            panel.allowedContentTypes = [.json]
        }
        panel.nameFieldStringValue = "MacNativeMonitor-settings.json"
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self else { return }
            do {
                let data = try SettingsStore.exportJSON(self.store.settings)
                try data.write(to: url, options: .atomic)
                self.flash(status: "Exported to \(url.lastPathComponent)")
            } catch {
                let a = NSAlert(error: error)
                a.beginSheetModal(for: self.window!)
            }
        }
    }

    @objc private func importSettings() {
        let panel = NSOpenPanel()
        if #available(macOS 11.0, *) {
            panel.allowedContentTypes = [.json]
        }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self else { return }
            do {
                let data = try Data(contentsOf: url)
                let imported = try SettingsStore.importJSON(data)
                self.store.update({ $0 = imported }, widgetsChanged: true, intervalChanged: true)
                AppearanceMode(rawValue: imported.appearance).apply()
                self.loadValues()
                self.markClean()
                self.flash(status: "Imported \(url.lastPathComponent)")
            } catch {
                let a = NSAlert(error: error)
                a.messageText = "Import failed"
                a.informativeText = "The file is not a valid Mac Native Monitor settings JSON."
                a.beginSheetModal(for: self.window!)
            }
        }
    }

    @objc private func resetSettings() {
        store.update({ $0 = MonitorSettings.defaultSettings }, widgetsChanged: true, intervalChanged: true)
        AppearanceMode(rawValue: "system").apply()
        loadValues()
        markClean()
        flash(status: "Restored defaults")
    }

    // MARK: v0.4 immediate-apply handlers

    /// v0.4: the refresh interval applies as soon as the field is committed
    /// (Enter or focus loss) instead of waiting for Save.
    @objc private func intervalFieldChanged() {
        guard let v = Double(intervalField.stringValue.replacingOccurrences(of: ",", with: ".")),
              v >= 0.2, v <= 30 else {
            // Invalid input: snap the field back to the saved value so it
            // never lies about what is in effect.
            intervalField.stringValue = String(format: "%g", store.settings.refreshInterval)
            flash(status: "Interval must be 0.2 – 30")
            return
        }
        if abs(v - store.settings.refreshInterval) > 0.0001 {
            // v0.5: immediate effect on the scheduler; persists with Save.
            store.apply({ $0.refreshInterval = v }, intervalChanged: true)
            flash(status: "Interval \(String(format: "%g", v)) s")
        }
    }

    // MARK: widget drag-reorder (v0.6)

    /// The dragged row order, applied live: the settings model is reordered
    /// immediately (the main window re-listens and follows) and widgetsChanged
    /// makes the status bar re-partition too. Throttled during a drag so the
    /// form stays smooth; the final commit on drop is always delivered.
    /// Like every other edit it stays UNSAVED until Save — Cancel reverts it.
    private func widgetOrderChanged(_ ids: [String], isFinal: Bool = false) {
        guard isFinal || Date().timeIntervalSince(lastOrderCommit) > 0.1 else { return }
        lastOrderCommit = Date()
        store.apply({ s in
            s.widgets.sort { a, b in
                let ia = ids.firstIndex(of: a.id) ?? Int.max
                let ib = ids.firstIndex(of: b.id) ?? Int.max
                return ia < ib
            }
        }, widgetsChanged: true)
        if isFinal {
            flash(status: "Widget order changed — Save to keep")
        }
    }

    /// Re-position the form rows to match the settings model's order (used
    /// after Save/Cancel/Import/Reset so the form always mirrors what is live).
    private func syncWidgetRowOrder() {
        guard let anyRow = widgetRows.values.first,
              let content = anyRow.superview as? NSStackView else { return }
        let rowsNow = content.arrangedSubviews.compactMap { $0 as? WidgetRowView }
        guard !rowsNow.isEmpty else { return }
        // Desired order: the stored widget order first, then any row without
        // a stored entry (defensive — buildForm falls back to the catalog).
        let byID = Dictionary(uniqueKeysWithValues: rowsNow.map { ($0.widgetID, $0) })
        var desired: [WidgetRowView] = []
        for wc in store.settings.widgets { if let r = byID[wc.id] { desired.append(r) } }
        for r in rowsNow where !desired.contains(where: { $0 === r }) { desired.append(r) }
        guard desired.map(\.widgetID) != rowsNow.map(\.widgetID) else { return }
        // v0.7 FIX: the old version anchored at an ARBITRARY dictionary row
        // (widgetRows.values.first is not necessarily the topmost row), which
        // relocated every row to the wrong stack index — the form came out
        // scrambled. Instead: detach the whole row block and re-insert it in
        // the desired order at the index where the block started. Rows are
        // contiguous (buildForm adds them back to back, and every reorder
        // moves them as a block).
        let anchorIdx = rowsNow.compactMap { content.arrangedSubviews.firstIndex(of: $0) }.min()!
        for r in rowsNow { content.removeArrangedSubview(r); r.removeFromSuperview() }
        for (i, r) in desired.enumerated() { content.insertArrangedSubview(r, at: anchorIdx + i) }
        for r in desired { WidgetUI.repinWidths(r, in: content, hInset: 20) }
    }

    /// v0.4: widget visibility applies the moment it is toggled.
    @objc private func widgetCheckChanged(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        let on = sender.state == .on
        // v0.5: immediate effect; persists with Save.
        store.apply({
            if let i = $0.widgets.firstIndex(where: { $0.id == id }) {
                $0.widgets[i].visible = on
            }
        }, widgetsChanged: true)
    }

    /// v0.4: the menu-bar checkbox applies the moment it is flipped — the
    /// status line updates without pressing Save.
    @objc private func menuBarCheckChanged(_ sender: NSButton) {
        let raw = sender.identifier?.rawValue ?? ""
        guard raw.hasPrefix("menubar-") else { return }
        let id = String(raw.dropFirst("menubar-".count))
        let on = sender.state == .on
        // v0.5: immediate effect; persists with Save.
        store.apply({
            if let i = $0.widgets.firstIndex(where: { $0.id == id }) {
                $0.widgets[i].menuBar = on
            }
        }, menuBarChanged: true)
    }

    /// v0.4: the timeframe dropdown applies at once — every graph reads it.
    @objc private func timeframeChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        guard idx >= 0, idx < MonitorSettings.timeframeOptions.count else { return }
        let opt = MonitorSettings.timeframeOptions[idx]
        if opt.seconds != store.settings.graphWindowSeconds {
            // v0.5: immediate effect (every graph reads it live); Save persists.
            store.apply({ $0.graphWindowSeconds = opt.seconds })
            flash(status: "Timeframe \(opt.label)")
        }
    }

    /// v0.16: the smoothing dropdown applies at once (the status line reads
    /// the setting on every sample); Save persists.
    @objc private func smoothChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        guard idx >= 0, idx < MonitorSettings.smoothOptions.count else { return }
        let opt = MonitorSettings.smoothOptions[idx]
        if opt.seconds != store.settings.statusSmoothSeconds {
            store.apply({ $0.statusSmoothSeconds = opt.seconds })
            flash(status: "Status smoothing \(opt.label)")
        }
    }

    /// v0.16k: the averaging checkbox applies at once (every graph reads it
    /// on the next draw); Save persists.
    @objc private func graphAvgChanged(_ sender: NSButton) {
        let on = sender.state == .on
        if on != store.settings.graphAvgPoints {
            store.apply({ $0.graphAvgPoints = on })
            flash(status: on ? "Point averaging on" : "Point averaging off")
        }
    }

    @objc private func graphPaddingChanged() {
        let v = Double(graphPaddingField.stringValue.replacingOccurrences(of: ",", with: "."))
        guard let v else { return }
        let clamped = min(max(v, 0), 64)
        if clamped != store.settings.graphPadding {
            store.apply({ $0.graphPadding = clamped })
        }
    }

    @objc private func smoothGraphsChanged(_ sender: NSButton) {
        let on = sender.state == .on
        if on != store.settings.smoothGraphs {
            store.apply({ $0.smoothGraphs = on })
            flash(status: on ? "Smooth graphs on" : "Smooth graphs off")
        }
    }

    @objc private func headDotsChanged(_ sender: NSButton) {
        let on = sender.state == .on
        if on != store.settings.showHeadDots {
            store.apply({ $0.showHeadDots = on })
            flash(status: on ? "Last-value dots on" : "Last-value dots off")
        }
    }

    // MARK: v0.5 unsaved-changes tracking (draft layer)

    private func markClean() {
        lastSaved = store.savedSettings
    }

    /// True when any form control differs from the last PERSISTED settings.
    /// The window size is excluded: resizing the main window while the
    /// settings are open must not make the settings dirty.
    private func hasUnsavedChanges() -> Bool {
        guard let saved = lastSaved else { return false }
        var s = store.settings
        guard collect(into: &s) else { return true }   // invalid input counts as changed
        var a = s, b = saved
        a.windowWidth = 0; a.windowHeight = 0
        b.windowWidth = 0; b.windowHeight = 0
        return a != b
    }

    /// v0.5: ANY text field committing (Enter or focus loss) pushes the whole
    /// form into the LIVE settings immediately — sensor keys, patterns and
    /// ranges take effect on the next sampler tick without pressing Save.
    /// Persistence still belongs to the Save button.
    func controlTextDidEndEditing(_ obj: Notification) {
        commitFormToLive()
    }

    private func commitFormToLive() {
        var s = store.settings
        guard collect(into: &s) else { return }   // invalid mid-edit state: keep live as-is
        store.apply({ $0 = s })
    }

    /// v0.4: ask before closing when there are unsaved changes.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowClose { return true }
        guard hasUnsavedChanges() else { return true }
        guard let window else { return true }
        let a = NSAlert()
        a.messageText = "Unsaved changes"
        a.informativeText = "The settings window has changes that have not been saved."
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Discard")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { [weak self] resp in
            guard let self else { return }
            switch resp {
            case .alertFirstButtonReturn:
                self.saveAndApply()          // persists, then closes
            case .alertSecondButtonReturn:
                // v0.5: Discard reverts the LIVE settings to the persisted
                // snapshot too — the running app and the file agree again.
                self.store.discard()
                self.loadValues()
                self.markClean()
                self.allowClose = true
                self.window?.close()
            default:
                break                          // Cancel: stay open
            }
        }
        return false
    }

    /// v0.10: small editor for an indicator's description. The text shows as
    /// a hover tooltip over the indicator's values in the main window. Like
    /// every other edit it goes into the live settings — Save to keep.
    /// v0.16d: the sheet edits BOTH fields — the long description and the
    /// one-line brief; the brief is what the row label and the main-window
    /// hover tooltip show.
    @objc private func editDescription(_ sender: NSButton) {
        guard let window, let id = sender.identifier?.rawValue, !id.isEmpty else { return }
        let cfg = store.settings.widgets.first(where: { $0.id == id })
        let current = cfg?.desc ?? WidgetCatalog.defaultDesc(for: id)
        let currentBrief = (cfg?.brief.isEmpty ?? true) ? WidgetCatalog.defaultBrief(for: id) : (cfg?.brief ?? "")
        let title = cfg?.title ?? WidgetCatalog.title(for: id)

        let alert = NSAlert()
        alert.messageText = "Describe \"\(title)\""
        alert.informativeText = ("The brief shows as the gray label on this row and as the\n"
            + "tooltip when you hover the indicator in the main window.\n"
            + "The long description is the fallback when the brief is empty.")
        // v0.16e: fixed-frame container instead of a stack — the stack inside
        // an NSAlert accessory collapsed the fields; the main description is
        // now a THREE-LINE text view.
        let W: CGFloat = 380
        let descTV = NSTextView(frame: NSRect(x: 0, y: 0, width: W, height: 58))
        descTV.string = current
        descTV.font = NSFont.systemFont(ofSize: 11)
        descTV.isRichText = false
        descTV.isAutomaticQuoteSubstitutionEnabled = false
        let descScroll = NSScrollView(frame: NSRect(x: 0, y: 48, width: W, height: 58))
        descScroll.documentView = descTV
        descScroll.borderType = .bezelBorder
        descScroll.hasVerticalScroller = true
        descScroll.autohidesScrollers = true
        let descCap = NSTextField(labelWithString: "Description (3 lines):")
        descCap.font = NSFont.systemFont(ofSize: 10)
        descCap.textColor = .secondaryLabelColor
        descCap.frame = NSRect(x: 0, y: 110, width: W, height: 14)
        let briefField = NSTextField(frame: NSRect(x: 0, y: 6, width: W, height: 22))
        briefField.stringValue = currentBrief
        let briefCap = NSTextField(labelWithString: "Brief description (tooltip):")
        briefCap.font = NSFont.systemFont(ofSize: 10)
        briefCap.textColor = .secondaryLabelColor
        briefCap.frame = NSRect(x: 0, y: 32, width: W, height: 14)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: W, height: 126))
        container.addSubview(descCap)
        container.addSubview(descScroll)
        container.addSubview(briefCap)
        container.addSubview(briefField)
        alert.accessoryView = container
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = descTV
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let text = descTV.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let brief = briefField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            self.store.apply({ s in
                guard let i = s.widgets.firstIndex(where: { $0.id == id }) else { return }
                s.widgets[i].desc = String(text.prefix(140))
                s.widgets[i].brief = String(brief.prefix(80))
            }, widgetsChanged: true) // main window re-reads the text when it rebuilds
            self.briefLabels[id]?.stringValue = brief.isEmpty ? WidgetCatalog.defaultBrief(for: id) : brief
            self.flash(status: "Description updated — Save to keep")
        }
    }

    /// Brief status hint in the window title (no modal interruption).
    private func flash(status: String) {
        window?.title = "Settings — \(status)"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.window?.title = "Mac Native Monitor — Settings"
        }
    }
}

// MARK: - WidgetRowView: drag-reorderable settings row (v0.6 → v0.8)
//
// A stack row dragged with the REAL NSDragging system: grab the row (the ⠿
// handle marks it; checkboxes keep their own clicks), an accent insertion
// line shows where it will land, and the drop reorders the stack. The
// controller receives the new id order on drop, so the main window and the
// status bar follow the reorder immediately. (v0.6/v0.7's hand-rolled
// mouseDragged swap compared the dragged row's OWN static centre against its
// neighbours — a value that never changes mid-drag — so no swap could ever
// trigger; the dragging-session path below is the reliable one.)
final class WidgetRowView: NSStackView, NSDraggingSource {
    /// Pasteboard type carrying the dragged widget's id.
    static let dragType = NSPasteboard.PasteboardType("com.macnativedonitor.widgetrow")

    /// Widget id this row represents (the reorder order is emitted as ids).
    var widgetID: String = ""
    /// The ⠿ handle: clicks on it drag the row instead of selecting text.
    weak var gripView: NSView?
    /// (new id order, isFinalCommit). Fired on drop with the final order.
    var reorderBlock: (([String], Bool) -> Void)?

    // v0.8 drag state
    private var dragStartWindowPoint: NSPoint?
    private var rowDragActive = false
    private enum DropSide { case none, above, below }
    private var dropSide: DropSide = .none

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.5, alpha: 0.04).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        // v0.8: accent insertion line while another row hovers above/below it.
        if dropSide != .none {
            NSColor.controlAccentColor.setFill()
            let h: CGFloat = 3
            let y = isFlipped
                ? (dropSide == .above ? 0 : bounds.maxY - h)
                : (dropSide == .above ? bounds.maxY - h : 0)
            NSBezierPath(roundedRect: NSRect(x: 2, y: y, width: bounds.width - 4, height: h),
                         xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    /// Gap margin claimed around the row for hit-testing. The settings
    /// stack spaces rows ~10px apart; a drop (or press) released in that
    /// dead zone finds no view and silently cancels the drag, so each row
    /// claims a margin into the gaps. Adjacent margins meet at the gap
    /// centre; z-order decides overlaps, which is deterministic.
    private static let hitPadding: CGFloat = 6

    override func hitTest(_ point: NSPoint) -> NSView? {
        // `point` arrives in SUPERVIEW (stack) coordinates — proven by probe:
        // a nested hitTest receives the point unconverted, and `frame` lives
        // in that same system, so the two are directly comparable. (v0.8 bug:
        // the first gap-claim compared the superview-coord point against
        // `bounds` — the row's OWN coords — so every row except the one at
        // the stack origin failed the guard and went dead: no checkbox
        // clicks, no drags.) Default machinery first: it resolves every
        // in-bounds point correctly, exactly like the pre-v0.8 rows.
        guard let v = super.hitTest(point) else {
            // Nothing under the point: it sits in a gap between rows (or off
            // the stack). Claim the gap margin so a press/drop released there
            // still lands on this row instead of silently cancelling the drag.
            return frame.insetBy(dx: 0, dy: -Self.hitPadding).contains(point) ? self : nil
        }
        // v0.8: the WHOLE row is the drag handle — the ⠿ grip, the widget
        // name and the spacer are non-editable labels; clicks on them drag
        // the row (v0.6/v0.7 only redirected the grip, so the label-filled
        // middle of a row ate the mouse and never started a drag).
        // Checkboxes and buttons keep their own clicks.
        if v === self || v === gripView { return self }
        if let label = v as? NSTextField, !label.isEditable { return self }
        return v
    }

    // MARK: dragging the row (source)

    override func mouseDown(with event: NSEvent) {
        dragStartWindowPoint = event.locationInWindow
        rowDragActive = false
        // Intentionally not calling super: the row itself is the drag handle.
        // Checkbox subviews receive their own clicks through hitTest.
    }

    override func mouseDragged(with event: NSEvent) {
        guard !rowDragActive, let start = dragStartWindowPoint else { return }
        let now = event.locationInWindow
        // Threshold so an ordinary click never starts a drag session.
        guard abs(now.x - start.x) + abs(now.y - start.y) > 6 else { return }
        rowDragActive = true
        beginDragging(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        dragStartWindowPoint = nil
    }

    private func beginDragging(with event: NSEvent) {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else {
            return
        }
        cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        // v0.8: the writer MUST hand out dragType — a bare NSString writer
        // lands in .string, and the rows read dragType, so every drop was
        // silently rejected (drag session ran, nothing moved).
        let item = NSDraggingItem(pasteboardWriter: RowIDWriter(widgetID: widgetID))
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    /// Required by NSDraggingSource: the drag hands out a copy of the row id.
    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    /// The REAL source-side end callback. v0.8 fix: the previous
    /// `draggingEnded(_ session: NSDraggingSession)` matched no protocol
    /// method (NSDraggingSource's end callback is
    /// draggingSession:endedAtPoint:operation:, imported into Swift as
    /// draggingSession(_:endedAt:operation:)), so it never fired and row
    /// state was never reset after a drag.
    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint,
                         operation: NSDragOperation) {
        // Fires after a drop OR a cancelled drag — reset source state.
        rowDragActive = false
        dragStartWindowPoint = nil
        setDropSide(.none)
    }

    // MARK: receiving drops (destination)

    private func canAccept(_ info: NSDraggingInfo) -> Bool {
        guard !widgetID.isEmpty else {
            return false
        }
        guard let draggedID = info.draggingPasteboard.string(forType: Self.dragType) else {
            return false
        }
        guard draggedID != widgetID else {
            return false
        }
        return true
    }

    private func cursorSide(_ info: NSDraggingInfo) -> DropSide {
        let p = convert(info.draggingLocation, from: nil)
        // "above" = the half that comes first in the stack's visual order;
        // a non-flipped view grows upward, a flipped one downward.
        let upperHalf = isFlipped ? p.y < bounds.midY : p.y > bounds.midY
        return upperHalf ? .above : .below
    }

    private func setDropSide(_ s: DropSide) {
        guard dropSide != s else { return }
        dropSide = s
        needsDisplay = true
    }

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        guard canAccept(info) else { return [] }
        setDropSide(cursorSide(info))
        return .copy
    }

    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        let ok = canAccept(info)
        if ok { setDropSide(cursorSide(info)) }
        return ok ? .copy : []
    }

    override func draggingExited(_ info: NSDraggingInfo?) {
        setDropSide(.none)
    }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        let rowsInStack = (superview as? NSStackView)?.arrangedSubviews
            .compactMap { $0 as? WidgetRowView } ?? []
        guard canAccept(info),
              let stack = superview as? NSStackView,
              let draggedID = info.draggingPasteboard.string(forType: Self.dragType),
              let sourceRow = rowsInStack.first(where: { $0.widgetID == draggedID }),
              sourceRow !== self,
              let targetIdx = stack.arrangedSubviews.firstIndex(of: self),
              let sourceIdx = stack.arrangedSubviews.firstIndex(of: sourceRow) else { return false }
        // Landing slot: directly above/below this target row. Removing the
        // source first shifts the target's index when it sat before the slot.
        let base = (dropSide == .below) ? targetIdx + 1 : targetIdx
        let insertIdx = sourceIdx < base ? base - 1 : base
        stack.removeArrangedSubview(sourceRow)
        sourceRow.removeFromSuperview()
        stack.insertArrangedSubview(sourceRow,
                                   at: min(max(0, insertIdx), stack.arrangedSubviews.count))
        WidgetUI.repinWidths(sourceRow, in: stack, hInset: 20)
        // Clear every row's insertion line, then commit the new order.
        for r in stack.arrangedSubviews.compactMap({ $0 as? WidgetRowView }) {
            r.setDropSide(.none)
        }
        let ids = stack.arrangedSubviews.compactMap { $0 as? WidgetRowView }.map(\.widgetID)
        reorderBlock?(ids, true)
        return true
    }
}

/// v0.8: minimal NSPasteboardWriting that hands the dragged widget id over
/// under WidgetRowView.dragType (a bare NSString would land in .string and
/// the rows never find it — the drop is rejected without any error).
private final class RowIDWriter: NSObject, NSPasteboardWriting {
    private let widgetID: String
    init(widgetID: String) { self.widgetID = widgetID }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [WidgetRowView.dragType]
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == WidgetRowView.dragType ? widgetID as NSString : nil
    }

    func writingOptions(forType type: NSPasteboard.PasteboardType) -> NSPasteboard.WritingOptions {
        []
    }
}