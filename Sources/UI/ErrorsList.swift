import AppKit

// v0.15: the big error list behind the System Errors card button — a
// resizable window with a per-source filter ("All" + every process seen in
// the retained ring) and a live-updating table. Data comes from
// SystemErrorsStore, which the widget feeds on every sampler tick; a 1 Hz
// timer refreshes the table while the window is visible.

final class SystemErrorsStore {
    static let shared = SystemErrorsStore()
    var latest: LogErrorSample?
}

final class ErrorsListController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = ErrorsListController()
    private var window: NSWindow?
    private let table = NSTableView()
    private let popup = NSPopUpButton()
    private let countLabel = NSTextField(labelWithString: "")
    private var timer: Timer?
    private var allEntries: [LogEntry] = []
    private var filter: String? = nil   // nil = All

    private var filtered: [LogEntry] {
        guard let f = filter else { return allEntries }
        return allEntries.filter { $0.process == f }
    }

    func show() {
        if window == nil { build() }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refresh()
        timer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 520),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "System Errors — unified log"
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: 560, height: 320)
        w.delegate = self

        popup.addItem(withTitle: "All")
        popup.target = self
        popup.action = #selector(filterChanged)
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabelColor
        countLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [popup, countLabel])
        bar.orientation = .horizontal
        bar.spacing = 10
        bar.translatesAutoresizingMaskIntoConstraints = false

        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        for (title, width) in [("Time", 110.0), ("Level", 52.0), ("Process", 150.0), ("Message", 480.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(title))
            c.title = title
            c.width = width
            c.minWidth = 60
            table.addTableColumn(c)
        }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(bar)
        content.addSubview(scroll)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        w.contentView = content
        w.center()
        window = w
    }

    @objc private func filterChanged() { refresh() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        timer?.invalidate()
        timer = nil
        return true
    }

    /// Rebuild the filter options (source counts change with every scan) and
    /// reload the table; the user's selection survives — matched by process
    /// prefix, because the count inside each title changes between scans.
    func refresh() {
        guard let w = window, w.isVisible else { return }
        let l = SystemErrorsStore.shared.latest
        let entries = l?.entries ?? []
        allEntries = entries
        let selTitle = popup.titleOfSelectedItem ?? ""
        let selProc: String? = selTitle.hasPrefix("All") ? nil
            : selTitle.components(separatedBy: " — ").first
        popup.removeAllItems()
        popup.addItem(withTitle: "All — \(entries.count)")
        for sc in l?.sourceCounts ?? [] {
            popup.addItem(withTitle: "\(sc.process) — \(sc.count)")
        }
        if let selProc,
           let idx = popup.itemTitles.firstIndex(where: { $0.hasPrefix(selProc + " — ") }) {
            popup.selectItem(at: idx)
        }
        let title = popup.titleOfSelectedItem ?? ""
        filter = title.hasPrefix("All") ? nil : title.components(separatedBy: " — ").first
        countLabel.stringValue = "\(filtered.count) of \(entries.count) entries"
        table.reloadData()
    }

    // MARK: NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let e = filtered[row]
        let text: String
        switch tableColumn?.identifier.rawValue ?? "" {
        case "Time": text = e.time
        case "Level": text = e.level
        case "Process": text = e.process
        default: text = e.message
        }
        let f = NSTextField(labelWithString: text)
        f.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        f.usesSingleLineMode = true
        f.lineBreakMode = .byTruncatingTail
        return f
    }
}

extension ErrorsListController: NSWindowDelegate {}