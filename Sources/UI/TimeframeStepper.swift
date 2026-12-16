import AppKit

// MARK: - TimeframeStepperView (v0.16j)
//
// Toolbar control in the form "[-] <current timeframe> [+]": two round
// buttons with the current preset's title CENTERED in a fixed-width slot
// between them. The slot is as wide as the longest preset title, so
// stepping through the presets never resizes the item and never moves the
// buttons — the distance between − and + is constant for every value.
// The buttons cycle the same list the Settings ▸ General dropdown offers;
// the dropdown itself stays for direct jumps.
final class TimeframeStepperView: NSView {
    /// Called with -1 / +1; the host resolves the list, persists and refreshes.
    var onStep: ((Int) -> Void)?

    private let label = NSTextField(labelWithString: "—")
    private let minusButton = NSButton()
    private let plusButton = NSButton()

    private static let buttonSide: CGFloat = 22
    private static let buttonGap: CGFloat = 4

    /// Fixed label slot: the widest preset title + padding, so the buttons
    /// sit at the same distance for every value ("it should not change the
    /// size — the current timeframe is centered between the buttons").
    static let slotWidth: CGFloat = {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let w = MonitorSettings.timeframeOptions
            .map { ($0.label as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 60
        return ceil(w) + 10
    }()

    static var totalWidth: CGFloat { slotWidth + 2 * buttonSide + 2 * buttonGap }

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
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        minusButton.leadingAnchor.constraint(equalTo: leadingAnchor).isActive = true
        plusButton.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
        minusButton.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        plusButton.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        label.leadingAnchor.constraint(equalTo: minusButton.trailingAnchor,
                                       constant: Self.buttonGap).isActive = true
        label.trailingAnchor.constraint(equalTo: plusButton.leadingAnchor,
                                        constant: -Self.buttonGap).isActive = true
        label.widthAnchor.constraint(equalToConstant: Self.slotWidth).isActive = true
        label.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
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
        if let exact = opts.first(where: { $0.seconds == cur }) {
            label.stringValue = exact.label
        } else if let near = opts.min(by: { abs($0.seconds - cur) < abs($1.seconds - cur) }) {
            label.stringValue = near.label
        }
    }

    @objc private func stepMinus() { onStep?(-1) }
    @objc private func stepPlus() { onStep?(1) }
}