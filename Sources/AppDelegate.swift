import AppKit

extension NSToolbarItem.Identifier {
    static let appearanceToggle = NSToolbarItem.Identifier("appearanceToggle")
    static let settingsButton = NSToolbarItem.Identifier("settingsButton")
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSToolbarDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var vc: MainViewController!
    private var statusItem: NSStatusItem?
    private var appearanceItem: NSToolbarItem?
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
        window.title = "Mac Native Monitor"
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
        window.delegate = self      // resize → saveWindowSize (debounced)

        let toolbar = NSToolbar(identifier: "MainToolbar")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        if #available(macOS 11.0, *) {
            window.toolbarStyle = .unified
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
        [.flexibleSpace, .appearanceToggle, .settingsButton]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .space, .appearanceToggle, .settingsButton]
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

    // MARK: status item

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.title = " …"
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .regular)
        }
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Show / Hide Window", action: #selector(toggleWindow), keyEquivalent: ""))
        menu.items.last?.target = self
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.items.last?.target = self
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "About Mac Native Monitor", action: #selector(showAbout), keyEquivalent: ""))
        menu.items.last?.target = self
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        statusItem = item
    }

    /// v0.3: the status line is assembled from the per-widget "Status bar"
    /// checkboxes (Settings → Widgets). Defaults keep the v0.2 readout
    /// (CPU / memory / temp / power); GPU, network, fans and disks are opt-in.
    private func updateStatusTitle(_ s: Sample) {
        guard let button = statusItem?.button else { return }
        let widgets = SettingsStore.shared.settings.widgets
        func on(_ id: String) -> Bool { widgets.first(where: { $0.id == id })?.menuBar ?? false }
        var parts: [String] = []
        if on("cpu"), let c = s.cpu { parts.append(String(format: "⚡%d%%", Int(c.totalPct.rounded()))) }
        if on("memory"), let m = s.mem { parts.append(String(format: "▦%.0fG", Double(m.usedBytes) / 1e9)) }
        if on("gpu"), let g = s.gpu {
            if let u = g.utilPct {
                parts.append(String(format: "🎮%d%%", Int(u.rounded())))
            } else {
                parts.append(String(format: "🎮%.0fG", Double(g.inUseBytes) / 1e9))
            }
        }
        if on("temps"), let t = s.temp, let v = t.cpuMax ?? t.gpuMax { parts.append(String(format: "🌡%d°", Int(v.rounded()))) }
        if on("power"), let p = s.power, let w = p.chipWatts { parts.append(String(format: "%.0fW", w)) }
        if on("network"), let n = s.net {
            parts.append("↓\(Fmt.compact(n.rxBytesPerSec)) ↑\(Fmt.compact(n.txBytesPerSec))")
        }
        if on("fans"), let f = s.fans, !f.isEmpty {
            let maxRpm = f.map(\.currentRPM).max() ?? 0
            parts.append("🌀\(Fmt.compact(maxRpm))")
        }
        if on("disks"), let d = s.disk, let r = d.readRate, let w = d.writeRate {
            parts.append("💾\(Fmt.compact(r))↓\(Fmt.compact(w))↑")
        }
        button.title = parts.isEmpty ? "—" : parts.joined(separator: " ")
    }

    // MARK: actions

    @objc private func toggleWindow() {
        if window.isVisible {
            window.orderOut(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    @objc private func showAbout() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Mac Native Monitor",
            .applicationVersion: version,
        ])
    }
}