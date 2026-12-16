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
        "system": 78, "cpu": 294, "memory": 180, "gpu": 212, "temps": 132,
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
            // v0.14: tighter gap under the window header (the unified
            // toolbar + title row); 12 pt read as dead space.
            root.topAnchor.constraint(equalTo: doc.topAnchor, constant: 6),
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
        adaptGraphHeights()   // v0.13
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
            // over its values in the main window. v0.16d: the one-line BRIEF
            // is the tooltip; the long description is the fallback.
            applyToolTip(cfg.brief.isEmpty ? cfg.desc : cfg.brief, to: cardView)
            built.append((w, cardView))
            widgets.append(w)
        }

        if twoColumnMode && built.count >= 2 {
            // --- two columns (v0.4) ---
            root.orientation = .horizontal
            root.alignment = .top
            root.spacing = 12
            // v0.13: no distribution set — the widthAnchor equality below
            // equalizes the column widths, and alignment .top keeps each
            // column at its natural content height. (Old .fillEqually/.fill
            // stretched BOTH columns to the root's full height; the short
            // column's leftover space was then dumped into its FIRST card —
            // the Temperatures phantom gap and the periodic jump.)
            let col1 = makeColumn()
            let col2 = makeColumn()
            root.addArrangedSubview(col1)
            root.addArrangedSubview(col2)
            col1.widthAnchor.constraint(equalTo: col2.widthAnchor).isActive = true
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
            // v0.13: bottom filler. Root's height = the TALLER column's
            // natural height (col1 = 960 pt); the shorter column is stretched
            // to match, and the surplus used to land in its FIRST card —
            // the Temperatures phantom gap, which also grew/shrank whenever
            // the Disks card changed height (the periodic "jump"). A
            // near-zero-hugging filler soaks the surplus at the column's
            // bottom instead, keeping every card at its natural height.
            for col in [col1, col2] {
                let filler = NSView()
                filler.setContentHuggingPriority(.init(1), for: .vertical)
                filler.setContentCompressionResistancePriority(.init(1), for: .vertical)
                col.addArrangedSubview(filler)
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
        // v0.13: fresh cards come back at their base graph height — adapt
        // to the current viewport right away (hysteresis reset).
        lastAdaptClipH = 0
        lastAdaptFits = []
        adaptGraphHeights()
    }

    private func makeColumn() -> NSStackView {
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .width
        col.spacing = 2
        col.translatesAutoresizingMaskIntoConstraints = false
        return col
    }

    // MARK: - v0.13 adaptive graph heights
    //
    // The two columns are rarely equal (left ~960 pt vs right ~815 pt) and
    // the viewport sits between them: the tall column scrolls a little,
    // the short one leaves dead space. Instead, every graph in a column
    // absorbs that column's difference to the viewport — within
    // [graphMinH, graphMaxH] — so both columns fill the window. Whatever
    // the caps cannot absorb stays as it was: dead space (bottom filler)
    // or an active scroller.

    private let graphMinH: CGFloat = 60
    private let graphMaxH: CGFloat = 140
    private var lastAdaptClipH: CGFloat = 0
    private var lastAdaptFits: [CGFloat] = []

    private func collectGraphs(in v: NSView, into out: inout [GraphView]) {
        if let g = v as? GraphView { out.append(g) }
        for sub in v.subviews { collectGraphs(in: sub, into: &out) }
    }

    private func adaptGraphHeights() {
        // isViewLoaded guard: rebuildWidgets() also runs from loadView, and
        // touching `self.view` there re-enters _loadViewIfRequired forever.
        guard isViewLoaded, let root = rootStack, let scroll = view as? NSScrollView else { return }
        let clipH = scroll.contentView.bounds.height
        guard clipH > 240 else { return }
        var cols: [NSStackView] = []
        if twoColumnMode, root.arrangedSubviews.count == 2 {
            cols = root.arrangedSubviews.compactMap { $0 as? NSStackView }
        } else {
            cols = [root]
        }
        guard !cols.isEmpty else { return }
        let fits = cols.map { $0.fittingSize.height }
        // Recompute only when the viewport or a column's content height
        // changed materially (window resize, volume mount/unmount, widget
        // toggle); otherwise this is a cheap no-op on every layout pass.
        let unchanged = !lastAdaptFits.isEmpty
            && abs(clipH - lastAdaptClipH) < 0.5
            && fits.count == lastAdaptFits.count
            && zip(fits, lastAdaptFits).allSatisfy({ abs($0.0 - $0.1) < 2 })
        if unchanged { return }
        lastAdaptClipH = clipH
        lastAdaptFits = fits
        // doc height = root + 12 + 12 pins; no scroll while doc <= clip.
        let target = clipH - 24
        for (col, fit) in zip(cols, fits) {
            var graphs: [GraphView] = []
            collectGraphs(in: col, into: &graphs)
            guard fit > 0, !graphs.isEmpty else { continue }
            let delta = (target - fit) / CGFloat(graphs.count)
            guard abs(delta) > 0.5 else { continue }
            for g in graphs {
                guard let c = g.heightConstraint else { continue }
                c.constant = min(max(c.constant + delta, graphMinH), graphMaxH)
            }
        }
    }

    func apply(_ s: Sample) {
        updateColumnModeIfNeeded()
        for w in widgets { w.apply(s) }
        // v0.13: safety net — in-place content changes (a volume mounting
        // grows the Disks card) also re-fit the graph heights.
        adaptGraphHeights()
    }
}