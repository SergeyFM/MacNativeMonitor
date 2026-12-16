import AppKit

// MARK: - TimeframeStepperView (v0.16j, dropdown restored v0.16k)
//
// Toolbar control in the form "[-] <timeframe dropdown> [+]": two round
// buttons flanking the REAL dropdown list (the same presets the Settings ▸
// General row offers), so a direct jump stays one click away while −/+ step
// through the same values. The middle slot has a FIXED width — as wide as
// the widest preset title plus the popup's arrow chrome — so selecting or
// stepping never resizes the item and the buttons sit at the same distance
// for every value ("the current timeframe is centered between the buttons").
final class TimeframeStepperView: NSView {
    /// Called with -1 / +1; the host resolves the list, persists and refreshes.
    var onStep: ((Int) -> Void)?
    /// Called with the picked preset's seconds (dropdown selection).
    var onPick: ((Double) -> Void)?

    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let minusButton = NSButton()
    private let plusButton = NSButton()

    private static let buttonSide: CGFloat = 22
    private static let buttonGap: CGFloat = 4
    /// Extra chrome an NSPopUpButton needs beyond its widest title (arrow
    /// + bezel insets); measured once so the fixed slot never clips.
    private static let popupChrome: CGFloat = 34

    /// Fixed popup slot: widest preset title + chrome, so the control's size
    /// is identical for every selection.
    static let popupWidth: CGFloat = {
        let font = NSFont.menuFont(ofSize: 0)
        let w = MonitorSettings.timeframeOptions
            .map { ($0.label as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 60
        return ceil(w) + popupChrome
    }()

    static var totalWidth: CGFloat { popupWidth + 2 * buttonSide + 2 * buttonGap }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.totalWidth, height: 24))
        translatesAutoresizingMaskIntoConstraints = false

        minusButton.title = "−"
        plusButton.title = "+"
        for b in [minusButton, plusButton] {
            b.bezelStyle = .rounded
            b.font = .systemFont(ofSize: 13, weight: .medium)
            b.target = self
            b.action = b === minusButton ? #selector(stepMinus) : #selector(stepPlus)
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: Self.buttonSide).isActive = true
            b.heightAnchor.constraint(equalToConstant: Self.buttonSide).isActive = true
            addSubview(b)
        }
        popup.addItems(withTitles: MonitorSettings.timeframeOptions.map { $0.label })
        popup.target = self
        popup.action = #selector(picked)
        popup.translatesAutoresizingMaskIntoConstraints = false
        addSubview(popup)

        minusButton.leadingAnchor.constraint(equalTo: leadingAnchor).isActive = true
        plusButton.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
        minusButton.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        plusButton.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        popup.leadingAnchor.constraint(equalTo: minusButton.trailingAnchor,
                                       constant: Self.buttonGap).isActive = true
        popup.trailingAnchor.constraint(equalTo: plusButton.leadingAnchor,
                                        constant: -Self.buttonGap).isActive = true
        popup.widthAnchor.constraint(equalToConstant: Self.popupWidth).isActive = true
        popup.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.totalWidth, height: 24)
    }

    /// Show the live value (exact match, else the nearest preset — the same
    /// snap rule the settings decoder uses).
    func refresh() {
        let cur = SettingsStore.shared.settings.graphWindowSeconds
        let opts = MonitorSettings.timeframeOptions
        if let exact = opts.firstIndex(where: { $0.seconds == cur }) {
            popup.selectItem(at: exact)
        } else if let near = opts.indices.min(by: {
            abs(opts[$0].seconds - cur) < abs(opts[$1].seconds - cur)
        }) {
            popup.selectItem(at: near)
        }
    }

    @objc private func picked() {
        let idx = popup.indexOfSelectedItem
        guard idx >= 0, idx < MonitorSettings.timeframeOptions.count else { return }
        onPick?(MonitorSettings.timeframeOptions[idx].seconds)
    }

    @objc private func stepMinus() { onStep?(-1) }
    @objc private func stepPlus() { onStep?(1) }
}