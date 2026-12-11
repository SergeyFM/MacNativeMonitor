import AppKit

// Main monitor window host: assembles the visible widgets listed in
// Settings into width-stretching cards. One column at normal widths;
// v0.4: once the content is at least `twoColumnMinWidth` wide, the layout
// switches to TWO columns (greedy height-balanced packing, catalog order
// preserved within each column) and switches back when narrowed. Widgets
// resize with the window (stack alignment .width + custom views draw from
// bounds). Window profiles (named widget arrangements) can be added later
// by swapping the widget list source — the host contract stays the same.
final class MainViewController: NSViewController {
    /// Injected by AppDelegate before/after loadView; forwarded to widgets.
    var history: History? {
        didSet { widgets.forEach { $0.history = history } }
    }

    /// v0.4: content width (points) at which the layout switches to two
    /// columns. Below this the single full-width column is kept.
    static let twoColumnMinWidth: CGFloat = 820

    /// Estimated card heights (points) used only to balance the two columns
    /// greedily; small errors just make the columns slightly uneven.
    private static let estimatedHeights: [String: CGFloat] = [
        "system": 78, "cpu": 180, "memory": 180, "gpu": 212, "temps": 132,
        "fans": 132, "power": 148, "bandwidth": 132, "disks": 190, "network": 148,
        "processes": 92,
    ]

    private var widgets: [MonitorWidget] = []
    private var rootStack: NSStackView!
    private var twoColumnMode = false

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true

        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false // size comes from constraints (width = clip, height = content)
        scroll.documentView = doc

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .width
        root.spacing = 2
        // Margins live in the pinning constants below, NOT in edgeInsets:
        // forceWidths pins arranged subviews to the stack's frame edges,
        // which would bypass edgeInsets and drop the margins.
        root.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(root)
        var constraints = [
            root.topAnchor.constraint(equalTo: doc.topAnchor, constant: 12),
            root.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 14),
            root.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -14),
            root.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -12),
        ]
        constraints.append(doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor))
        NSLayoutConstraint.activate(constraints)
        rootStack = root

        rebuildWidgets()

        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsDidChange(_:)),
            name: .settingsDidChange, object: nil)

        self.view = scroll
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func settingsDidChange(_ note: Notification) {
        if note.userInfo?["widgets"] as? Bool == true {
            rebuildWidgets()
        }
    }

    /// v0.10: description tooltips — small hover bubbles over an indicator's
    /// text. Applied to every text label of the card so the bubble appears
    /// wherever the user hovers within it; the graph keeps its own (unused)
    /// tooltip slot.
    private func applyToolTip(_ tip: String, to card: NSView) {
        guard !tip.isEmpty else { return }
        if let label = card as? NSTextField { label.toolTip = tip }
        for sub in card.subviews { applyToolTip(tip, to: sub) }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateColumnModeIfNeeded()
    }

    /// v0.4: switch between one/two columns when the width crosses the
    /// threshold. Also called from apply(_:) as a safety net in case the
    /// layout pass does not deliver a resize.
    private func updateColumnModeIfNeeded() {
        guard let root = rootStack else { return }
        let w = root.frame.width > 0 ? root.frame.width : view.bounds.width - 28
        let want = w >= Self.twoColumnMinWidth
        if want != twoColumnMode {
            twoColumnMode = want
            rebuildWidgets()
        }
    }

    /// Rebuild the card list from the current settings (visible widgets, in
    /// the user's stored order — v0.6 drag-reorder in Settings). Called on
    /// load, after widget changes and when the one/two-column mode flips.
    private func rebuildWidgets() {
        guard let root = rootStack else { return }
        for v in root.arrangedSubviews {
            root.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        widgets = []

        let configs = SettingsStore.shared.settings.widgets.filter(\.visible)
        var built: [(MonitorWidget, NSView)] = []
        for cfg in configs {
            guard let w = WidgetRegistry.make(cfg.id) else { continue }
            w.history = history
            let cardView = w.makeCard()
            // v0.10: the indicator's description shows as a hover tooltip
            // over its values in the main window.
            applyToolTip(cfg.desc, to: cardView)
            built.append((w, cardView))
            widgets.append(w)
        }

        if twoColumnMode && built.count >= 2 {
            // --- two columns (v0.4) ---
            root.orientation = .horizontal
            root.alignment = .top
            root.spacing = 12
            root.distribution = .fillEqually
            let col1 = makeColumn()
            let col2 = makeColumn()
            root.addArrangedSubview(col1)
            root.addArrangedSubview(col2)
            // v0.9: column-major split — the user's widget order IS the
            // reading flow: column 1 keeps the leading run of cards, column
            // 2 the rest, split where the estimated heights balance best.
            // The old greedy packer sent each card to the currently shorter
            // column; that preserved order only WITHIN a column and
            // scattered the sequence across both — reordering a card in
            // Settings could make it appear at the top of the other column
            // (drag "GPU after CPU" -> GPU rendered first on the left).
            let costs = built.map { (Self.estimatedHeights[$0.0.id] ?? 100) + 8 }
            let total = costs.reduce(0, +)
            var split = 1
            var acc: CGFloat = 0
            var bestDiff = CGFloat.greatestFiniteMagnitude
            for k in 1..<costs.count {
                acc += costs[k - 1]
                let diff = abs(2 * acc - total)
                if diff < bestDiff { bestDiff = diff; split = k }
            }
            for (i, pair) in built.enumerated() {
                let col = i < split ? col1 : col2
                if !col.arrangedSubviews.isEmpty { col.addArrangedSubview(WidgetUI.spacer()) }
                col.addArrangedSubview(pair.1)
            }
        } else {
            // --- single column ---
            root.orientation = .vertical
            root.alignment = .width
            root.spacing = 2
            root.distribution = .fill
            for (i, pair) in built.enumerated() {
                if i > 0 { root.addArrangedSubview(WidgetUI.spacer()) }
                root.addArrangedSubview(pair.1)
            }
        }

        // Enforce full-width layout explicitly (NSStackView .width alignment
        // alone proved unreliable — cards shrank to content and trailing-aligned).
        WidgetUI.forceWidths(in: root)
        root.layoutSubtreeIfNeeded()
    }

    private func makeColumn() -> NSStackView {
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .width
        col.spacing = 2
        col.translatesAutoresizingMaskIntoConstraints = false
        return col
    }

    func apply(_ s: Sample) {
        updateColumnModeIfNeeded()
        for w in widgets { w.apply(s) }
    }
}