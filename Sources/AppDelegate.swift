import AppKit

extension NSToolbarItem.Identifier {
    static let appearanceToggle = NSToolbarItem.Identifier("appearanceToggle")
    static let settingsButton = NSToolbarItem.Identifier("settingsButton")
    static let timeframeMenu = NSToolbarItem.Identifier("timeframeMenu")   // v0.7
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSToolbarDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var vc: MainViewController!
    private var statusItem: NSStatusItem?
    private var appearanceItem: NSToolbarItem?
    /// v0.7: graph-timeframe picker in the toolbar — a menu item (clock icon)
    /// whose menu is rebuilt on open so the checkmark follows the live value.
    private var timeframeStepper: TimeframeStepperView?   // v0.16j
    private var settingsController: SettingsWindowController?
    private let sampler = Sampler()
    private var lastSample: Sample?
    /// Debounced window-size persistence (v0.3).
    private var resizeSaveWork: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settings = SettingsStore.shared
        AppearanceMode(rawValue: settings.settings.appearance).apply()

        vc = MainViewController()
        vc.history = sampler.history
        // v0.3: window size is persisted in settings.json (clamped to the
        // sanity bounds in MonitorSettings) instead of a hardcoded rect.
        let saved = settings.settings
        let winW = saved.windowWidth
        let winH = saved.windowHeight
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: winW, height: winH),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Mac Native Monitor v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")"
        // Classic contentView pattern: the VC's view gets an explicit frame and
        // autoresizing, instead of contentViewController's constraint-based
        // sizing (which collapsed the window to the view's zero frame).
        let contentView = vc.view
        contentView.frame = NSRect(x: 0, y: 0, width: winW, height: winH)
        contentView.autoresizingMask = [.width, .height]
        window.contentView = contentView
        window.setContentSize(NSSize(width: winW, height: winH))
        window.center()
        window.minSize = NSSize(width: MonitorSettings.minWindowWidth,
                                height: MonitorSettings.minWindowHeight)
        window.isRestorable = false // settings live in settings.json, not window state
        // Our `window` property is the sole owner: if AppKit released it on close
        // (the default), the property would dangle and the status-item reopen
        // (makeKeyAndOrderFront) would crash. Keep the object alive.
        window.isReleasedWhenClosed = false
        window.delegate = self      // resize → saveWindowSize (debounced)

        let toolbar = NSToolbar(identifier: "MainToolbar")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        if #available(macOS 11.0, *) {
            // v0.14: compact unified header — same single row of title +
            // buttons, shorter metrics than .unified (the old header read
            // as too tall).
            window.toolbarStyle = .unifiedCompact
        }

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        buildStatusItem()
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsDidChange(_:)),
            name: .settingsDidChange, object: nil)

        // Push the current (empty) state once so the UI has a stable shape.
        vc.apply(Sample())

        sampler.start { [weak self] s in
            self?.lastSample = s
            self?.vc.apply(s)
            self?.updateStatusTitle(s)
        }
        updateAppearanceButton()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false // menu-bar app: keep running with the window closed
    }

    @objc private func settingsDidChange(_ note: Notification) {
        if note.userInfo?["interval"] as? Bool == true {
            sampler.reschedule(interval: SettingsStore.shared.settings.refreshInterval)
        }
        // Widget flags changed: refresh the status line immediately so toggles
        // take effect without waiting for the next sample. v0.4: the
        // "menuBar" flag arrives when only a status-bar checkbox was flipped.
        if (note.userInfo?["widgets"] as? Bool == true ||
            note.userInfo?["menuBar"] as? Bool == true), let s = lastSample {
            updateStatusTitle(s)
        }
        // v0.16j: the toolbar stepper mirrors the live value, whatever
        // surface changed it (its own buttons, the Settings dropdown, or a
        // hand-edited settings.json reload).
        timeframeStepper?.refresh()
    }

    // MARK: window delegate

    /// v0.3: persist the window's content size (debounced) so the next launch
    /// reopens at the size the user chose.
    func windowDidResize(_ notification: Notification) {
        resizeSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let window = self.window, let content = window.contentView else { return }
            SettingsStore.shared.saveWindowSize(width: window.frame.width, height: content.frame.height)
        }
        resizeSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    // MARK: toolbar

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        // v0.3: icon-only toolbar buttons — no text labels, standard small
        // toolbar rendering (no custom views).
        switch itemIdentifier {
        case .timeframeMenu:
            // v0.16j: "[-] <current timeframe> [+]" — round buttons with the
            // live preset title centered in a fixed-width slot between them;
            // stepping never resizes the item. Same list as the Settings ▸
            // General dropdown, which stays for direct jumps.
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = ""
            item.paletteLabel = "Timeframe"
            item.toolTip = "Graph timeframe — − / + step through the presets"
            let stepper = TimeframeStepperView()
            stepper.onStep = { [weak self] dir in self?.stepTimeframe(dir) }
            stepper.onPick = { [weak self] secs in self?.setTimeframe(secs) }
            stepper.refresh()
            timeframeStepper = stepper
            item.view = stepper
            return item
        case .appearanceToggle:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = ""
            item.paletteLabel = "Appearance"
            item.toolTip = "Cycle system / dark / light appearance"
            item.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: "Appearance")
            item.target = self
            item.action = #selector(cycleAppearance)
            item.isBordered = true
            appearanceItem = item
            return item
        case .settingsButton:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = ""
            item.paletteLabel = "Settings"
            item.toolTip = "Settings"
            item.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")
            item.target = self
            item.action = #selector(openSettings)
            item.isBordered = true
            return item
        default:
            return nil
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .timeframeMenu, .appearanceToggle, .settingsButton]
    }
    
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .space, .timeframeMenu, .appearanceToggle, .settingsButton]
    }

    private func updateAppearanceButton() {
        guard let item = appearanceItem else { return }
        let mode = SettingsStore.shared.settings.appearance
        let symbol: String
        switch mode {
        case "dark": symbol = "moon.fill"
        case "light": symbol = "sun.max.fill"
        default: symbol = "circle.lefthalf.filled"
        }
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Appearance")
        item.toolTip = "Appearance: \(mode) — click to cycle"
    }

    @objc private func cycleAppearance() {
        let order = ["system", "dark", "light"]
        let current = SettingsStore.shared.settings.appearance
        let idx = order.firstIndex(of: current) ?? 0
        let next = order[(idx + 1) % order.count]
        AppearanceMode(rawValue: next).apply()
        SettingsStore.shared.update({ $0.appearance = next })
        updateAppearanceButton()
    }

    @objc private func openSettings() {
        if settingsController == nil {
            settingsController = SettingsWindowController()
        }
        settingsController?.showWindow(nil)
        settingsController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: timeframe picker (v0.7, stepper v0.16j)

    /// v0.16j: the toolbar stepper cycles the same option list as the
    /// Settings ▸ General dropdown. Persisted immediately like the old menu:
    /// graphs read the value live; the settings form reloads when it opens.
    /// A value that matches no option (hand-edited settings.json) steps from
    /// the NEAREST preset, mirroring the decoder's snap rule.
    func stepTimeframe(_ dir: Int) {
        let opts = MonitorSettings.timeframeOptions
        let cur = SettingsStore.shared.settings.graphWindowSeconds
        let idx = opts.firstIndex(where: { $0.seconds == cur })
            ?? opts.indices.min(by: { abs(opts[$0].seconds - cur) < abs(opts[$1].seconds - cur) })
            ?? 0
        let next = min(opts.count - 1, max(0, idx + dir))
        guard next != idx else { return }
        setTimeframe(opts[next].seconds)
    }

    /// v0.16k: single writer for the timeframe value — the toolbar stepper,
    /// the toolbar dropdown and the Settings dropdown all funnel through
    /// here, so every surface persists and notifies identically.
    func setTimeframe(_ value: Double) {
        guard value != SettingsStore.shared.settings.graphWindowSeconds else { return }
        SettingsStore.shared.update({ $0.graphWindowSeconds = value })
    }

    // MARK: status item

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.title = " …"
            // v0.5: fully monospaced font — every character (including the
            // padding spaces) has the same width, so fixed character counts
            // per status part keep the menu-bar item a constant length.
            // v0.16e: the title is attributed (symbol attachments + condensed
            // runs); this is only the fallback face for an empty readout.
            button.font = Self.statusFont
            // v0.11: NO menu attached. Left click opens the main window
            // directly; right click pops the small menu (statusItemClicked).
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showStatusMenu()
        } else {
            showMainWindow()
        }
    }

    /// v0.11: right-click menu. The old "Show / Hide Window" item is gone (a
    /// left click opens the window now); Settings/About/Quit stay reachable.
    private func showStatusMenu() {
        guard let button = statusItem?.button else { return }
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.items.last?.target = self
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "About Mac Native Monitor", action: #selector(showAbout), keyEquivalent: ""))
        menu.items.last?.target = self
        menu.addItem(.separator())
        // Quit keeps target nil → the responder chain delivers it to NSApp.
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        // Pop up just below the status button. Unflipped views (the default
        // for the status button) grow y upward, so "below" is y < 0; flipped
        // views would need y > height. isFlipped picks the right side.
        let pt = button.isFlipped
            ? NSPoint(x: 0, y: button.bounds.height + 2)
            : NSPoint(x: 0, y: -2)
        menu.popUp(positioning: nil, at: pt, in: button)
    }

    /// v0.11: left click on the status item brings the main window up —
    /// opened, or already open → key + front + app activated ("appears").
    private func showMainWindow() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// v0.16e: clicking the Dock tile while the window is closed brings it
    /// back. Without this handler AppKit just activates the app and the
    /// window "doesn't appear" after the user closed it.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showMainWindow() }
        return true
    }

    /// v0.3: the status line is assembled from the per-widget "Status bar"
    /// checkboxes (Settings → Widgets). Defaults keep the v0.2 readout
    /// (CPU / memory / temp / power); GPU, network, fans and disks are opt-in.
    ///
    /// v0.5 fixed-width fields: every part has a CONSTANT character count
    /// (space-padded, monospaced font), so the menu-bar item keeps the same
    /// total length while values change — only toggling which widgets are
    /// enabled changes the length. Fans show ALL fans with full RPM numbers.
    ///
    /// v0.9: left-align padding. Parts are now "icon + value + trailing pad":
    /// the icon sits FLUSH against its value (no drifting gap when the value
    /// changes width) while the part keeps a constant character count, so the
    /// menu-bar item length stays stable — the v0.5 guarantee, preserved.
    /// v0.16i: field padding with INVISIBLE spacers. Trailing spaces were
    /// the slide bug: in the condensed face a space advance (2.09 pt) is
    /// narrower than a digit (5.30 pt), so "3G" + two pad spaces and "276G"
    /// hold the same CHAR count but different pixel width — every widget
    /// after a changing field moved with it. Each field now pads with a
    /// clear 1×1 attachment up to a FIXED target width, so a field occupies
    /// identical pixels at every value up to that target; a value wider
    /// than its target expands it instead ("leave enough place for possible
    /// values, let it expand on unexpectedly big ones").
    /// Targets are per-format WORST-CASE widths, not 4×digit: in this face
    /// "M", "%" and "W" are wider than a digit, so "239M" (23.9 pt) would
    /// overflow a 4-digit field (21.2 pt) and shove everything after it.
    private static func strW(_ s: String) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: statusFont]).width
    }
    private static let wPCT = strW("100%")
    private static let wWATT = strW("999W")
    private static let wTEMP = strW("999°")
    private static let wFAN = strW("9999")
    private static let wSIZE = strW("999M")
    private static let clearImg: NSImage = {
        let i = NSImage(size: NSSize(width: 1, height: 1))
        i.lockFocus()
        NSColor.clear.set()
        NSRect(x: 0, y: 0, width: 1, height: 1).fill()
        i.unlockFocus()
        return i
    }()
    private func field(_ s: String, _ target: CGFloat) -> NSAttributedString {
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.statusFont, .baselineOffset: 0.7]
        let out = NSMutableAttributedString(string: s, attributes: attrs)
        let vw = (s as NSString).size(withAttributes: [.font: Self.statusFont]).width
        if target > vw {
            let att = NSTextAttachment()
            att.image = Self.clearImg
            att.bounds = NSRect(x: 0, y: 0, width: target - vw, height: 1)
            out.append(NSAttributedString(attachment: att))
        }
        return out
    }
    /// v0.16i: R/W pairs read as "<r> <w>" — a plain space replaces the
    /// slash; both halves keep their own fixed-width field.
    private func pair(_ r: String, _ w: String) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: field(r, Self.wSIZE))
        out.append(NSAttributedString(string: " ", attributes: [.font: Self.statusFont]))
        out.append(field(w, Self.wSIZE))
        return out
    }

    /// v0.16c: uniform gutter between status-line widgets.
    /// v0.16d: two spaces — the compact line needs less air per join.
    private static let statusGutter = "  "

    /// v0.16e: status-line font. Condensed with TABULAR digits (probed:
    /// ~25 % narrower than SF Mono, equal advance for 0/1/9) and one step
    /// smaller, so the line is compact without losing column alignment.
    /// Falls back to the system monospaced font where the face is missing.
    static let statusFont: NSFont =
        NSFont(name: "AvenirNextCondensed-Medium", size: NSFont.systemFontSize - 2)
        ?? .monospacedSystemFont(ofSize: NSFont.systemFontSize - 2, weight: .regular)

    /// v0.16e: one SF Symbol run for a status part — monochrome, template-
    /// tinted, the generally accepted small-size icon set (cpu, memorychip,
    /// display, network, fanblades, thermometer, internaldrive, bolt…).
    /// Emoji stays as the fallback when a symbol name is unknown.
    private func statusSymbolRun(_ name: String, fallback: String) -> NSAttributedString {
        let cfg = NSImage.SymbolConfiguration(pointSize: Self.statusFont.pointSize + 1.5, weight: .medium)
        if let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg) {
            img.isTemplate = true
            let att = NSTextAttachment()
            att.image = img
            // v0.16f: sink the symbol so its ink CENTER matches the digits'
            // ink midline; the offset is per symbol (see symbolBoundsY).
            att.bounds = NSRect(x: 0, y: Self.symbolBoundsY(name), width: img.size.width, height: img.size.height)
            return NSAttributedString(attachment: att)
        }
        return NSAttributedString(string: fallback + " ", attributes: [.font: Self.statusFont, .baselineOffset: 0.7])
    }

    // v0.16f: every SF Symbol keeps its ink at a different place inside its
    // image box (a wide flat drive glyph vs a tall bolt), so one shared
    // attachment offset cannot center them all. Measure each symbol's alpha
    // bounding box once and shift it so the ink CENTER lands on the digits'
    // ink center; "cpu" is the reference whose offset was visually verified.
    private static var symbolOffsetCache: [String: CGFloat] = [:]
    private static func symbolBoundsY(_ name: String) -> CGFloat {
        if let v = symbolOffsetCache[name] { return v }
        let refY: CGFloat = -3.5
        let refName = "cpu"
        let v: CGFloat
        if name == refName {
            v = refY
        } else {
            let (_, cs) = symbolInkCenter(name)
            let (_, cr) = symbolInkCenter(refName)
            v = refY + cr - cs
        }
        symbolOffsetCache[name] = v
        return v
    }

    /// (image height, ink-center distance from the image BOTTOM) of a symbol.
    private static func symbolInkCenter(_ name: String) -> (CGFloat, CGFloat) {
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil),
              let cfg = img.withSymbolConfiguration(
                  NSImage.SymbolConfiguration(pointSize: statusFont.pointSize + 1.5, weight: .medium))
        else { return (0, 0) }
        let w = max(1, Int(ceil(cfg.size.width)))
        let h = max(1, Int(ceil(cfg.size.height)))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return (0, 0) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        cfg.draw(in: NSRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
        NSGraphicsContext.restoreGraphicsState()
        var top = h, bot = -1
        if let data = rep.bitmapData {
            let bpr = rep.bytesPerRow
            for y in 0..<h {
                for x in 0..<w where data[y * bpr + x * 4 + 3] > 38 {
                    if y < top { top = y }
                    if y > bot { bot = y }
                }
            }
        }
        guard bot >= top else { return (CGFloat(h), CGFloat(h) / 2) }
        let centerFromBottom = CGFloat(h) - (CGFloat(top) + CGFloat(bot)) / 2
        return (CGFloat(h), centerFromBottom)
    }

    /// v0.16: light rolling average for the status line. Each metric keeps a
    /// ring of the last N samples (N = smoothing window / refresh interval)
    /// and the title renders the ring MEAN, so single-sample spikes stop
    /// flickering the menu bar. Window 0 (Off) = ring of one = raw values.
    /// Changing the window (or the refresh interval) trims/grows the rings on
    /// the next push, so the setting takes effect immediately.
    private struct StatusSmoother {
        private var rings: [String: [Double]] = [:]
        private var capacity = 1
        mutating func value(_ key: String, _ sample: Double, capacity cap: Int) -> Double {
            if cap != capacity {
                capacity = cap
                for (k, ring) in rings where ring.count > cap {
                    rings[k] = Array(ring.suffix(cap))
                }
            }
            var ring = rings[key] ?? []
            ring.append(sample)
            if ring.count > capacity { ring.removeFirst(ring.count - capacity) }
            rings[key] = ring
            return ring.reduce(0, +) / Double(ring.count)
        }
    }
    private var statusSmoother = StatusSmoother()

    private func updateStatusTitle(_ s: Sample) {
        guard let button = statusItem?.button else { return }
        let settings = SettingsStore.shared.settings
        let widgets = settings.widgets
        // v0.6: parts are built in the USER's widget order (the same order the
        // main window uses) — dragging a row in Settings reorders the status
        // line too. Ids without an indicator here (System, Processes) or
        // without data for this sample contribute nothing.
        // v0.9: every part is "icon + value" with the icon FLUSH against the
        // value (trailing padding keeps the fixed width) — the icon can never
        // drift away from its number, so ownership is never ambiguous. CPU
        // moved from ⚡ to 💻 (the bolt reads as "power", which is its own
        // widget now); Power gained the ⚡ icon it never had.
        // v0.16: rate parts follow the "[icon] R/W" pattern (network, memory
        // bandwidth) and Disks leads with the boot volume's free space; every
        // value passes through the rolling-average smoother above.
        // v0.16c: fields are RIGHT-aligned to a constant character count and
        // parts join with a uniform 3-space gutter — even distance between
        // widgets everywhere (the old trailing padding made the gap after a
        // short value, e.g. idle network, huge) and the line no longer slides
        // left/right when the last widget's value changes digit count.
        let iv = max(0.2, settings.refreshInterval)
        let cap = settings.statusSmoothSeconds <= 0
            ? 1 : max(1, Int((settings.statusSmoothSeconds / iv).rounded()))
        func part(for id: String) -> (sym: String, fallback: String, text: NSAttributedString)? {
            switch id {
            case "cpu":
                guard let c = s.cpu else { return nil }
                let v = statusSmoother.value("cpu", c.totalPct, capacity: cap)
                return ("cpu", "💻", field(String(format: "%d%%", Int(v.rounded())), Self.wPCT))
            case "memory":
                guard let m = s.mem else { return nil }
                let v = statusSmoother.value("mem", Double(m.usedBytes), capacity: cap)
                return ("memorychip", "💭", field(Fmt.compactShort(v), Self.wSIZE))
            case "gpu":
                guard let g = s.gpu else { return nil }
                if let u = g.utilPct {
                    let v = statusSmoother.value("gpu", u, capacity: cap)
                    return ("display", "🎮", field(String(format: "%d%%", Int(v.rounded())), Self.wPCT))
                }
                let v = statusSmoother.value("gpu.mem", Double(g.inUseBytes), capacity: cap)
                return ("display", "🎮", field(String(format: "%.0fG", v / 1e9), Self.wSIZE))
            case "temps":
                guard let t = s.temp, let v0 = t.cpuMax ?? t.gpuMax else { return nil }
                let v = statusSmoother.value("temp", v0, capacity: cap)
                return ("thermometer", "🌡", field(String(format: "%d°", Int(v.rounded())), Self.wTEMP))
            case "power":
                guard let p = s.power else { return nil }
                // v0.16h: the status line shows the SAME headline as the
                // POWER card — SMC PDTR wall Total first, chip rail only as
                // fallback. It used to lead with the chip aggregate, so the
                // two surfaces disagreed on every tick (62 W vs 101 W).
                guard let w0 = p.dcInWatts ?? p.chipWatts else { return nil }
                let w = statusSmoother.value("power", w0, capacity: cap)
                return ("bolt.fill", "⚡", field(String(format: "%.0fW", w), Self.wWATT))
            case "bandwidth":
                guard let b = s.bw else { return nil }
                // v0.16: read AND write as a pair, like the card — the old
                // sum hid the direction (write stays ~0 on most workloads).
                // v0.16i: the pair separator is a plain space, not a slash.
                let r = statusSmoother.value("bw.r", b.readGBs * 1e9, capacity: cap)
                let w = statusSmoother.value("bw.w", b.writeGBs * 1e9, capacity: cap)
                return ("gauge.with.needle", "💨",
                        pair(Fmt.compactShort(r), Fmt.compactShort(w)))
            case "network":
                guard let n = s.net else { return nil }
                // v0.16: globe + a simple "R W" pair (was bare ↓/↑ arrows).
                let r = statusSmoother.value("net.r", n.rxBytesPerSec, capacity: cap)
                let t = statusSmoother.value("net.t", n.txBytesPerSec, capacity: cap)
                return ("network", "🌐", pair(Fmt.compactShort(r), Fmt.compactShort(t)))
            case "fans":
                guard let f = s.fans, !f.isEmpty else { return nil }
                let out = NSMutableAttributedString()
                for (i, fan) in f.enumerated() {
                    if i > 0 {
                        out.append(NSAttributedString(string: " ", attributes: [.font: Self.statusFont]))
                    }
                    let v = statusSmoother.value("fan.\(i)", Double(fan.currentRPM), capacity: cap)
                    out.append(field(String(format: "%.0f", v), Self.wFAN))
                }
                return ("fanblades", "🌀", out)
            case "disks":
                guard let d = s.disk, let r = d.readRate, let w = d.writeRate else { return nil }
                // v0.16: "<free space> <R> <W>" — free space of the largest
                // (boot) volume first, then the I/O rates. Every field is
                // four digits wide like the rest of the line; the rare
                // five-char value (compactShort's G branch tops out at
                // 9995G) expands its field instead of padding the gap.
                let free = d.volumes.max(by: { $0.total < $1.total }).map { Double($0.available) } ?? 0
                let fv = statusSmoother.value("disk.free", free, capacity: cap)
                let rv = statusSmoother.value("disk.r", r, capacity: cap)
                let wv = statusSmoother.value("disk.w", w, capacity: cap)
                let out = NSMutableAttributedString(attributedString: field(Fmt.compactShort(fv), Self.wSIZE))
                out.append(NSAttributedString(string: " ", attributes: [.font: Self.statusFont]))
                out.append(field(Fmt.compactShort(rv), Self.wSIZE))
                out.append(NSAttributedString(string: " ", attributes: [.font: Self.statusFont]))
                out.append(field(Fmt.compactShort(wv), Self.wSIZE))
                return ("internaldrive", "💾", out)
            default:
                return nil
            }
        }
        let parts = widgets.filter(\.menuBar).compactMap { part(for: $0.id) }
        if parts.isEmpty {
            button.title = "—"
            return
        }
        // v0.16e: attributed line — SF Symbol attachment, flush value text,
        // uniform gutter. Constant field widths keep the item length stable.
        // v0.16f: the status-cell pins the baseline, so the text is lifted
        // with a per-run baselineOffset and the symbol is sunk with the
        // attachment bounds until both vertical centers sit mid-bar.
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.statusFont, .baselineOffset: 0.7]
        let attr = NSMutableAttributedString()
        for (i, p) in parts.enumerated() {
            if i > 0 { attr.append(NSAttributedString(string: Self.statusGutter, attributes: attrs)) }
            attr.append(statusSymbolRun(p.sym, fallback: p.fallback))
            attr.append(p.text)
        }
        button.attributedTitle = attr
    }

    // MARK: actions

    @objc private func showAbout() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Mac Native Monitor",
            .applicationVersion: version,
        ])
    }
}