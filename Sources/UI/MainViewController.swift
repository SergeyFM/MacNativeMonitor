import AppKit

// Main monitor window host: assembles the visible widgets listed in
// Settings into a vertically stacked, width-stretching card list. Widgets
// resize with the window (stack alignment .width + custom views draw from
// bounds). Window profiles (named widget arrangements) can be added later
// by swapping the widget list source — the host contract stays the same.
final class MainViewController: NSViewController {
    /// Injected by AppDelegate before/after loadView; forwarded to widgets.
    var history: History? {
        didSet { widgets.forEach { $0.history = history } }
    }

    private var widgets: [MonitorWidget] = []
    private var rootStack: NSStackView!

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

    /// Rebuild the card list from the current settings (visible widgets,
    /// catalog order). Called on load and after widget-visibility changes.
    private func rebuildWidgets() {
        guard let root = rootStack else { return }
        for v in root.arrangedSubviews {
            root.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        widgets = []
        let configs = SettingsStore.shared.settings.widgets.filter(\.visible)
        for (i, cfg) in configs.enumerated() {
            guard let w = WidgetRegistry.make(cfg.id) else { continue }
            w.history = history
            if i > 0 { root.addArrangedSubview(WidgetUI.spacer()) }
            root.addArrangedSubview(w.makeCard())
            widgets.append(w)
        }
        // Enforce full-width layout explicitly (NSStackView .width alignment
        // alone proved unreliable — cards shrank to content and trailing-aligned).
        WidgetUI.forceWidths(in: root)
        root.layoutSubtreeIfNeeded()
    }

    func apply(_ s: Sample) {
        for w in widgets { w.apply(s) }
    }
}