import AppKit

// MARK: - Widget system
//
// Every panel in the main window is a MonitorWidget: it builds its own card
// (header + content) and updates itself from a Sample. The host view
// controller (MainViewController) assembles the visible widgets listed in
// Settings, so widgets can be shown/hidden, reordered, and (later) arranged
// into named window profiles without touching widget code.

protocol MonitorWidget: AnyObject {
    /// Stable id referenced by WidgetConfig / settings export files.
    var id: String { get }
    var title: String { get }
    /// Injected by the host before makeCard(); nil until the sampler exists.
    var history: History? { get set }
    /// Build the card view (called once by the host).
    func makeCard() -> NSView
    /// Push one sample into the widget (main thread, once per tick).
    func apply(_ s: Sample)
}

extension MonitorWidget {
    var history: History? {
        get { nil }
        set { }
    }
}

// MARK: - Shared card UI helpers (ported from the original monolithic UI)

enum WidgetUI {
    /// Returns (card stack, content box). Widgets add rows into the box.
    static func card(_ title: String) -> (NSStackView, NSStackView) {
        let card = NSStackView()
        card.orientation = .vertical
        card.alignment = .width
        card.spacing = 2
        // Constraint-based so the parent stack's .width alignment can stretch
        // it (frame-based arranged subviews get stale/shrink-wrapped layout).
        card.translatesAutoresizingMaskIntoConstraints = false
        let header = NSTextField(labelWithString: title.uppercased())
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .secondaryLabelColor
        header.usesSingleLineMode = true
        header.translatesAutoresizingMaskIntoConstraints = false
        card.addArrangedSubview(header)
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .width
        box.spacing = 2
        box.translatesAutoresizingMaskIntoConstraints = false
        card.addArrangedSubview(box)
        return (card, box)
    }

    static func valueRow(_ parent: NSStackView, text: String = "—") -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        l.textColor = .labelColor
        l.usesSingleLineMode = true
        l.lineBreakMode = .byTruncatingTail
        l.maximumNumberOfLines = 1
        // Allow truncation at narrow window widths instead of forcing the
        // window (or scroll content) to grow to the text's intrinsic width.
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        l.setContentHuggingPriority(.defaultLow, for: .horizontal)
        parent.addArrangedSubview(l)
        return l
    }

    static func smallRow(_ parent: NSStackView, text: String = "—") -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        l.textColor = .secondaryLabelColor
        l.usesSingleLineMode = true
        l.lineBreakMode = .byTruncatingTail
        l.maximumNumberOfLines = 1
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        l.setContentHuggingPriority(.defaultLow, for: .horizontal)
        parent.addArrangedSubview(l)
        return l
    }

    static func graph(_ parent: NSStackView, color: NSColor, height: CGFloat,
                      capacity: Int = 120, fixedMax: Double? = nil) -> GraphView {
        let g = GraphView(color: color, capacity: capacity, fixedMax: fixedMax)
        g.translatesAutoresizingMaskIntoConstraints = false
        g.heightAnchor.constraint(equalToConstant: height).isActive = true
        parent.addArrangedSubview(g)
        return g
    }

    static func spacer(height: CGFloat = 8) -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.heightAnchor.constraint(equalToConstant: height).isActive = true
        return v
    }

    /// Deterministic full-width layout: for every VERTICAL stack in the tree,
    /// pin each arranged subview to the stack's leading+trailing edges with
    /// required constraints. NSStackView's own `.width` alignment proved
    /// unreliable (subviews shrink-wrapped to content and trailing-aligned),
    /// so width is enforced explicitly instead. Horizontal stacks are left
    /// alone — their arranged subviews keep intrinsic sizes / fillEqually.
    static func forceWidths(in view: NSView) {
        if let s = view as? NSStackView, s.orientation == .vertical {
            for arranged in s.arrangedSubviews {
                arranged.translatesAutoresizingMaskIntoConstraints = false
                arranged.leadingAnchor.constraint(equalTo: s.leadingAnchor).isActive = true
                arranged.trailingAnchor.constraint(equalTo: s.trailingAnchor).isActive = true
            }
        }
        for sub in view.subviews { forceWidths(in: sub) }
    }
}

// MARK: - Widgets

final class SystemWidget: MonitorWidget {
    let id = "system"
    let title = "System"
    var history: History?
    private var value: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box, text: SystemInfo.chipName)
        WidgetUI.smallRow(box, text: "\(SystemInfo.model) · macOS \(SystemInfo.osVersion) · \(SystemInfo.physicalCores) cores · \(Fmt.gb(Double(SystemInfo.totalMemory))) RAM")
        WidgetUI.smallRow(box, text: "up \(Fmt.uptime(Double(SystemInfo.bootSeconds)))")
        return card
    }

    func apply(_ s: Sample) {
        value.stringValue = "\(SystemInfo.chipName) · \(SystemInfo.physicalCores) cores"
    }
}

final class CPUWidget: MonitorWidget {
    let id = "cpu"
    let title = "CPU"
    var history: History?
    private var graph: GraphView!
    private var value: NSTextField!
    private var perCore: PerCoreView!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        graph = WidgetUI.graph(box, color: .systemGreen, height: 56)
        value = WidgetUI.valueRow(box)
        perCore = PerCoreView()
        perCore.translatesAutoresizingMaskIntoConstraints = false
        perCore.heightAnchor.constraint(equalToConstant: 34).isActive = true
        box.addArrangedSubview(perCore)
        return card
    }

    func apply(_ s: Sample) {
        if let c = s.cpu {
            value.stringValue = String(format: "Total %.1f%%  (%d cores)", c.totalPct, c.coreCount)
            perCore.setLevels(c.corePct)
        }
        graph.setData(history?.cpuPct ?? [])
    }
}

final class MemoryWidget: MonitorWidget {
    let id = "memory"
    let title = "Memory"
    var history: History?
    private var graph: GraphView!
    private var value: NSTextField!
    private var detail: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        graph = WidgetUI.graph(box, color: .systemBlue, height: 40)
        value = WidgetUI.valueRow(box)
        detail = WidgetUI.smallRow(box)
        return card
    }

    func apply(_ s: Sample) {
        if let m = s.mem {
            value.stringValue = String(format: "Used %.1f / %.0f GB (%.1f%%)",
                                          Double(m.usedBytes) / 1e9, Double(m.totalBytes) / 1e9, m.usedPct)
            var txt = String(format: "Wired %.1f GB · Compressed %.1f GB",
                                Double(m.wiredBytes) / 1e9, Double(m.compressedBytes) / 1e9)
            if m.swapTotalBytes > 0 {
                txt += String(format: " · Swap %.1f/%.1f GB",
                                 Double(m.swapUsedBytes) / 1e9, Double(m.swapTotalBytes) / 1e9)
            }
            if let lvl = m.statusLevel {
                txt += String(format: " · Pressure %.0f%%", Double(lvl) / 100)
            }
            detail.stringValue = txt
        }
        graph.setData(history?.memPct ?? [])
    }
}

final class GPUWidget: MonitorWidget {
    let id = "gpu"
    let title = "GPU"
    var history: History?
    private var value: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box)
        return card
    }

    func apply(_ s: Sample) {
        if let g = s.gpu {
            value.stringValue = String(format: "Memory: %.1f GB in use / %.1f GB allocated",
                                          Double(g.inUseBytes) / 1e9, Double(g.allocBytes) / 1e9)
        }
    }
}

final class TempWidget: MonitorWidget {
    let id = "temps"
    let title = "Temperatures"
    var history: History?
    private var value: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box)
        return card
    }

    func apply(_ s: Sample) {
        if let t = s.temp {
            var parts: [String] = []
            if let v = t.cpuAvg { parts.append(String(format: "CPU %.1f°C avg", v)) }
            if let v = t.cpuMax { parts.append(String(format: "%.1f°C max", v)) }
            if let v = t.gpuAvg { parts.append(String(format: "· GPU %.1f°C", v)) }
            value.stringValue = parts.isEmpty ? "no sensors found" : parts.joined(separator: " ")
        }
    }
}

final class FanWidget: MonitorWidget {
    let id = "fans"
    let title = "Fans"
    var history: History?
    private var value: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box)
        return card
    }

    func apply(_ s: Sample) {
        if let f = s.fans, !f.isEmpty {
            value.stringValue = f.map { String(format: "Fan%d %.0f RPM", $0.index, $0.currentRPM) }
                .joined(separator: " · ")
        } else {
            value.stringValue = "no fan sensors"
        }
    }
}

final class PowerWidget: MonitorWidget {
    let id = "power"
    let title = "Power"
    var history: History?
    private var graph: GraphView!
    private var value: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        graph = WidgetUI.graph(box, color: .systemOrange, height: 48)
        value = WidgetUI.valueRow(box)
        WidgetUI.smallRow(box, text: "Energy Model rails (IOReport, sudoless)")
        return card
    }

    func apply(_ s: Sample) {
        if let p = s.power {
            if let w = p.chipWatts {
                var txt = String(format: "Chip %.1f W", w)
                if let v = p.cpuWatts { txt += String(format: " · CPU %.1f", v) }
                if let v = p.gpuWatts { txt += String(format: " · GPU %.1f", v) }
                value.stringValue = txt
            }
            var rails: [String] = []
            if let v = p.ramWatts, v > 0.005 { rails.append(String(format: "DRAM %.1f", v)) }
            if let v = p.dcsWatts, v > 0.005 { rails.append(String(format: "DCS %.1f", v)) }
            if let v = p.aneWatts, v > 0.005 { rails.append(String(format: "ANE %.1f", v)) }
            if let v = p.gpuSramWatts, v > 0.005 { rails.append(String(format: "GPU SRAM %.1f", v)) }
            if !rails.isEmpty { value.stringValue += " · " + rails.joined(separator: " · ") }
            value.stringValue += String(format: "  [%d ch]", p.channelCount)
        }
        graph.setData(history?.chipWatts ?? [])
    }
}

final class DiskWidget: MonitorWidget {
    let id = "disks"
    let title = "Disks"
    var history: History?
    private var value: NSTextField!
    private var graph: GraphView!
    private var io: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box)
        graph = WidgetUI.graph(box, color: .systemTeal, height: 30)
        io = WidgetUI.smallRow(box)
        return card
    }

    func apply(_ s: Sample) {
        if let d = s.disk {
            if !d.volumes.isEmpty {
                value.stringValue = d.volumes.map { v in
                    String(format: "%@ %.0f/%.0f GB (%.0f%%)", v.name,
                           Double(v.total - v.available) / 1e9, Double(v.total) / 1e9, v.usedPct)
                }.joined(separator: " · ")
            }
            if let r = d.readRate, let w = d.writeRate {
                io.stringValue = String(format: "I/O  ↓ read %@ · ↑ write %@", Fmt.rate(r), Fmt.rate(w))
            }
            graph.setData(history?.diskRead ?? [])
        }
        // Two-series overlay would need a multi-graph view; v0.1 shows read only.
    }
}

final class NetworkWidget: MonitorWidget {
    let id = "network"
    let title = "Network"
    var history: History?
    private var rxGraph: GraphView!
    private var txGraph: GraphView!
    private var value: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        let pair = NSStackView()
        pair.orientation = .horizontal
        pair.distribution = .fillEqually
        pair.spacing = 6
        rxGraph = WidgetUI.graph(pair, color: .systemGreen, height: 40)
        txGraph = WidgetUI.graph(pair, color: .systemOrange, height: 40)
        box.addArrangedSubview(pair)
        value = WidgetUI.valueRow(box)
        WidgetUI.smallRow(box, text: "↓ receive · ↑ transmit (physical interfaces)")
        return card
    }

    func apply(_ s: Sample) {
        if let n = s.net {
            value.stringValue = String(format: "↓ %@ · ↑ %@   (total ↓ %@ · ↑ %@)",
                                          Fmt.rate(n.rxBytesPerSec), Fmt.rate(n.txBytesPerSec),
                                          Fmt.bytes(Double(n.totalRx)), Fmt.bytes(Double(n.totalTx)))
        }
        rxGraph.setData(history?.netRx ?? [])
        txGraph.setData(history?.netTx ?? [])
    }
}

final class ProcessWidget: MonitorWidget {
    let id = "processes"
    let title = "Processes"
    var history: History?
    private var cpuValue: NSTextField!
    private var memValue: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        cpuValue = WidgetUI.smallRow(box, text: "top CPU: —")
        memValue = WidgetUI.smallRow(box, text: "top MEM: —")
        return card
    }

    func apply(_ s: Sample) {
        if let pr = s.procs {
            if !pr.topCPU.isEmpty {
                cpuValue.stringValue = "top CPU: " + pr.topCPU.map {
                    String(format: "%@(%d) %.0f%%", $0.name, Int($0.pid), $0.cpuPct)
                }.joined(separator: ", ")
            }
            if !pr.topMemory.isEmpty {
                memValue.stringValue = "top MEM: " + pr.topMemory.map {
                    String(format: "%@(%d) %@", $0.name, Int($0.pid), Fmt.bytes(Double($0.rss)))
                }.joined(separator: ", ")
            }
        }
    }
}

// MARK: - Registry

enum WidgetRegistry {
    static func make(_ id: String) -> MonitorWidget? {
        switch id {
        case "system": return SystemWidget()
        case "cpu": return CPUWidget()
        case "memory": return MemoryWidget()
        case "gpu": return GPUWidget()
        case "temps": return TempWidget()
        case "fans": return FanWidget()
        case "power": return PowerWidget()
        case "disks": return DiskWidget()
        case "network": return NetworkWidget()
        case "processes": return ProcessWidget()
        default: return nil
        }
    }
}

// MARK: - Shared view + formatting helpers

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

enum Fmt {
    static func bytes(_ b: Double) -> String {
        if b < 1024 { return String(format: "%.0f B", b) }
        let kb = b / 1024
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1024
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        let gb = mb / 1024
        if gb < 1024 { return String(format: "%.1f GB", gb) }
        return String(format: "%.2f TB", gb / 1024)
    }

    static func rate(_ bps: Double) -> String {
        bytes(bps) + "/s"
    }

    static func gb(_ b: Double) -> String {
        String(format: "%.0f GB", b / 1e9)
    }

    static func uptime(_ bootEpoch: TimeInterval) -> String {
        let secs = max(0, Date().timeIntervalSince1970 - bootEpoch)
        let d = Int(secs) / 86400
        let h = (Int(secs) % 86400) / 3600
        let m = (Int(secs) % 3600) / 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }
}