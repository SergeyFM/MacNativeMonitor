import AppKit

// v0.15: the big error list behind the System Errors card button — a
// resizable window with a source filter ("All" + every process seen in the
// retained ring), a timeframe filter (10 min / hour / 24 h / all), per-column
// header tooltips, click-to-expand rows (the whole message on multiple
// lines) and a per-row button that searches the message in the default
// browser. Data comes from SystemErrorsStore, which the widget feeds on
// every sampler tick; a 1 Hz timer refreshes the table while visible.

final class SystemErrorsStore {
    static let shared = SystemErrorsStore()
    var latest: LogErrorSample?
}

/// NSTableHeaderCell has no toolTip (NSCell never grew one), so the per-column
/// hover bubbles are done on the header VIEW: identify the column under the
/// cursor and swap the view's toolTip — AppKit shows the bubble after the
/// hover delay on whatever the property reads at that moment.
final class TipHeaderView: NSTableHeaderView {
    weak var owner: ErrorsListController?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
                                       owner: self))
    }
    override func mouseMoved(with event: NSEvent) {
        guard let owner else { return }
        let t = owner.table
        let pt = convert(event.locationInWindow, from: nil)
        let idx = t.column(at: pt)
        if idx >= 0, idx < t.tableColumns.count {
            toolTip = owner.headerTips[t.tableColumns[idx].identifier.rawValue] ?? ""
            return
        }
        toolTip = ""
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
}

final class ErrorsListController: NSObject, NSTableViewDataSource, NSTableViewDelegate,
                                 NSGestureRecognizerDelegate {
    static let shared = ErrorsListController()
    private var window: NSWindow?
    private let _table = NSTableView()
    var table: NSTableView { _table }
    var headerTips: [String: String] = [:]
    private let popup = NSPopUpButton()
    private let timeframe = NSPopUpButton()
    private let countLabel = NSTextField(labelWithString: "")
    private var timer: Timer?
    private var allEntries: [LogEntry] = []
    private var sourceFilter: String? = nil          // nil = All
    private var timeframeSecs: TimeInterval? = nil   // nil = All
    private var expanded = Set<UInt64>()

    private static let rowHeight: CGFloat = 18
    private static let timeframes: [(String, TimeInterval?)] = [
        ("Last 10 min", 600), ("Last hour", 3600), ("Last 24 h", 86_400), ("All", nil),
    ]

    private var filtered: [LogEntry] {
        var list = allEntries
        if let tf = timeframeSecs {
            let cut = Date().timeIntervalSince1970 - tf
            list = list.filter { $0.epoch >= cut }
        }
        if let f = sourceFilter {
            list = list.filter { $0.process == f }
        }
        return list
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
        timeframe.addItems(withTitles: Self.timeframes.map { $0.0 })
        timeframe.selectItem(at: Self.timeframes.count - 1)   // "All"
        timeframe.target = self
        timeframe.action = #selector(timeframeChanged)
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabelColor
        countLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [popup, timeframe, countLabel])
        bar.orientation = .horizontal
        bar.spacing = 10
        bar.translatesAutoresizingMaskIntoConstraints = false

        table.dataSource = self
        table.delegate = self
        table.rowHeight = Self.rowHeight
        table.usesAlternatingRowBackgroundColors = true
        // hover bubbles per column (user: "especially Level — what does E mean")
        let tips: [(String, String)] = [
            ("Time", "Timestamp of the log entry, local time."),
            ("Level", "Severity in the unified log: E = error (messageType 16), F = fault (messageType 17, a kernel-level failure)."),
            ("Process", "The process — or the kernel — that emitted the entry."),
            ("Message", "Entry text. Click the row to expand the whole message on multiple lines; click again to collapse."),
            ("Search", "Open this message as a search query in your default browser."),
        ]
        headerTips = Dictionary(tips, uniquingKeysWith: { a, _ in a })
        let hv = TipHeaderView()
        hv.owner = self
        table.headerView = hv
        for (title, width) in [("Time", 110.0), ("Level", 52.0), ("Process", 150.0),
                               ("Message", 480.0), ("Search", 34.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(title))
            c.title = title == "Search" ? "" : title   // 34 pt can't spell "Search"
            c.width = width
            c.minWidth = 24
            table.addTableColumn(c)
        }
        // Message is the flexible column: with fixed widths the total (and the
        // Search column on its right edge) overflowed the clip.
        table.columnAutoresizingStyle = .noColumnAutoresizing
        let click = NSClickGestureRecognizer(target: self, action: #selector(rowClicked(_:)))
        click.delegate = self
        table.addGestureRecognizer(click)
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
        DispatchQueue.main.async { [weak self] in self?.fitColumns() }
    }

    @objc private func filterChanged() { refresh() }
    @objc private func timeframeChanged() { refresh() }

    func windowDidResize(_ notification: Notification) { fitColumns() }

    /// Message absorbs whatever the clip has left after the fixed columns.
    private func fitColumns() {
        guard let sv = table.enclosingScrollView else { return }
        let clip = sv.contentSize.width
        guard clip > 0 else { return }
        let spacing = table.intercellSpacing.width * 4
        let fixed: CGFloat = 110 + 52 + 150 + 34 + spacing
        let scroller: CGFloat = sv.hasVerticalScroller ? 16 : 0
        let msg = max(160, clip - fixed - scroller)
        table.tableColumns.first { $0.identifier.rawValue == "Message" }?.width = msg
    }

    // Row clicks expand/collapse; clicks inside the Search column belong to
    // the row's button, so the gesture must not swallow them.
    func gestureRecognizerShouldBegin(_ gesture: NSGestureRecognizer) -> Bool {
        guard let click = gesture as? NSClickGestureRecognizer else { return true }
        let idx = table.column(at: click.location(in: table))
        guard idx >= 0, idx < table.tableColumns.count else { return true }
        return table.tableColumns[idx].identifier.rawValue != "Search"
    }

    @objc private func rowClicked(_ gesture: NSClickGestureRecognizer) {
        let row = table.row(at: gesture.location(in: table))
        guard row >= 0, row < filtered.count else { return }
        let uid = filtered[row].uid
        if expanded.contains(uid) { expanded.remove(uid) } else { expanded.insert(uid) }
        table.reloadData()
    }

    @objc private func openSearch(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let uid = UInt64(raw.split(separator: "-").last ?? ""),
              let e = allEntries.first(where: { $0.uid == uid }) else { return }
        var q = e.message
        if q.count > 400 { q = String(q.prefix(400)) }
        let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        if let url = URL(string: "https://www.google.com/search?q=\(enc)") {
            NSWorkspace.shared.open(url)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        timer?.invalidate()
        timer = nil
        return true
    }

    /// Rebuild the filter options (source counts change with every scan) and
    /// reload the table; both selections survive — the source by process
    /// prefix (the count inside each title changes between scans), the
    /// timeframe by its static title.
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
        sourceFilter = title.hasPrefix("All") ? nil : title.components(separatedBy: " — ").first
        let tfTitle = timeframe.titleOfSelectedItem ?? "All"
        timeframeSecs = Self.timeframes.first { $0.0 == tfTitle }?.1
        countLabel.stringValue = "\(filtered.count) of \(entries.count) entries"
        table.reloadData()
    }

    // MARK: NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard row < filtered.count, expanded.contains(filtered[row].uid) else {
            return Self.rowHeight
        }
        let width = max(200.0, (table.tableColumns.first { $0.identifier.rawValue == "Message" }?.width ?? 480) - 16)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let rect = (filtered[row].message as NSString).boundingRect(
            with: NSSize(width: width, height: 4000),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return min(max(rect.height, Self.rowHeight) + 12, 400)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < filtered.count else { return nil }
        let e = filtered[row]
        let id = tableColumn?.identifier.rawValue ?? ""
        if id == "Search" {
            let b = NSButton()
            b.isBordered = false
            b.imagePosition = .imageOnly
            b.image = NSImage(systemSymbolName: "globe", accessibilityDescription: "Search in browser")
            b.contentTintColor = .secondaryLabelColor
            b.identifier = NSUserInterfaceItemIdentifier("uid-\(e.uid)")
            b.target = self
            b.action = #selector(openSearch(_:))
            b.toolTip = "Search this message in your default browser"
            return b
        }
        let text: String
        var wrap = false
        switch id {
        case "Time": text = e.time
        case "Level": text = e.level
        case "Process": text = e.process
        default:
            text = e.message
            wrap = expanded.contains(e.uid)
        }
        let f = NSTextField(labelWithString: text)
        f.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        if wrap {
            f.usesSingleLineMode = false
            f.maximumNumberOfLines = 0
            f.lineBreakMode = .byWordWrapping
            f.cell?.wraps = true
            f.cell?.isScrollable = false
        } else {
            f.usesSingleLineMode = true
            f.lineBreakMode = .byTruncatingTail
        }
        return f
    }
}

extension ErrorsListController: NSWindowDelegate {}