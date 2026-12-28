// The settings panel in the middle of the window. It shows and reports choices; TerminalView stores and applies them,
// at once, so the terminal around the panel is the preview.
import AppKit
import MatrixCore

final class SettingsBox: NSView, NSTableViewDataSource, NSTableViewDelegate {
    /// nil is the built-in font.
    var fontChosen: (String?) -> Void = { _ in }
    /// 1 is the density the preset was tuned with.
    var densityChosen: (Double) -> Void = { _ in }
    var checksDailyChosen: (Bool) -> Void = { _ in }
    var closed: () -> Void = {}

    private var checksDaily: Bool
    private lazy var updates = BarButton("", help: "") { [unowned self] in
        checksDaily.toggle()
        showUpdates()
        checksDailyChosen(checksDaily)
    }
    private let families: [String?] = [nil] + monospacedFamilies()
    private let table = FontTable(), slider = SquareSlider(), amount = NSTextField(labelWithString: "")

    init(font: String?, density: Double, checksDaily: Bool) {
        self.checksDaily = checksDaily
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = srgb(0x07130D).cgColor
        layer?.borderColor = srgb(0x1D5A38).cgColor
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false

        func label(_ text: String, _ size: CGFloat, _ color: NSColor) -> NSTextField {
            let l = NSTextField(labelWithString: text)
            l.font = .monospacedSystemFont(ofSize: size, weight: .regular)
            l.textColor = color
            return l
        }

        table.addTableColumn(NSTableColumn())
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 26
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.focusRingType = .none
        table.allowsEmptySelection = false
        table.dataSource = self
        table.setAccessibilityLabel("Font")
        table.close = { [unowned self] in closed() }
        table.sideways = { [unowned self] in choose(density: slider.doubleValue + 0.1 * $0) }
        let list = NSScrollView()
        list.documentView = table
        list.drawsBackground = false
        let row = families.firstIndex(of: font) ?? 0
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.delegate = self  // from here on a selection is the person's choice

        (slider.minValue, slider.maxValue, slider.doubleValue) = (0, 2, density)
        slider.isContinuous = true
        slider.refusesFirstResponder = true  // the arrow keys stay with the list, which passes left and right on
        slider.target = self
        slider.action = #selector(slid)
        slider.setAccessibilityLabel("Rain density")
        amount.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        amount.textColor = ink
        showAmount()
        showUpdates()

        let gap = NSView(), updateGap = NSView(), buttonGap = NSView(), hint = label("↑↓ font  ←→ rain", 11, muted)
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let heading = NSStackView(views: [label("Rain density", 12, muted), gap, amount])
        let checking = NSStackView(views: [label("Check for updates daily", 12, muted), updateGap, updates])
        let buttons = NSStackView(views: [
            hint, buttonGap,
            BarButton("Defaults", help: "Built-in font, 100% rain") { [unowned self] in
                table.selectRowIndexes([0], byExtendingSelection: false)
                table.scrollRowToVisible(0)
                choose(density: 1)
            },
            BarButton("Done  esc", selected: true, help: "Close (Escape)") { [unowned self] in closed() },
        ])
        let all = NSStackView(views: [label("Settings", 15, ink), label("Font", 12, muted), list, heading, slider, checking, buttons])
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 8
        all.setCustomSpacing(16, after: all.arrangedSubviews[0])
        all.setCustomSpacing(18, after: list)
        all.setCustomSpacing(12, after: slider)
        all.setCustomSpacing(18, after: checking)
        all.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 16, right: 20)
        all.translatesAutoresizingMaskIntoConstraints = false
        addSubview(all)
        // Half a row at the bottom shows that the list goes on.
        let height = list.heightAnchor.constraint(equalToConstant: table.rowHeight * min(CGFloat(families.count), 6.5))
        height.priority = .defaultHigh  // a low window takes from the list first
        let width = widthAnchor.constraint(equalToConstant: 440)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            all.leadingAnchor.constraint(equalTo: leadingAnchor), all.trailingAnchor.constraint(equalTo: trailingAnchor),
            all.topAnchor.constraint(equalTo: topAnchor), all.bottomAnchor.constraint(equalTo: bottomAnchor),
            width, height,
        ] + [list, heading, slider, checking, buttons].map { $0.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -40) })
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func focus() {
        window?.makeFirstResponder(table)
        layoutSubtreeIfNeeded()
        table.scrollRowToVisible(table.selectedRow)
    }

    @objc private func slid() { choose(density: slider.doubleValue) }

    private func choose(density: Double) {
        slider.doubleValue = (density * 20).rounded() / 20
        showAmount()
        densityChosen(slider.doubleValue)
    }

    private func showAmount() { amount.stringValue = "\(Int((slider.doubleValue * 100).rounded()))%" }

    private func showUpdates() { updates.show(checksDaily ? "On" : "Off", selected: checksDaily, help: "Asks GitHub once a day for the latest version") }

    // Clicks beside the controls must not fall through to the terminal.
    override func mouseDown(with _: NSEvent) {}

    // MARK: Fonts

    private func name(_ row: Int) -> String { families[row] ?? "UDEV Gothic 35 (built in)" }

    func numberOfRows(in _: NSTableView) -> Int { families.count }

    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        let text = NSTextField(labelWithString: name(row)), holder = NSView()
        text.font = GlyphAtlas.faces(of: families[row], size: 14)[0]
        text.textColor = ink
        text.lineBreakMode = .byTruncatingTail
        text.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 10), text.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor, constant: -10),
        ])
        return holder
    }

    func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? { SquareRow() }
    func tableView(_: NSTableView, typeSelectStringFor _: NSTableColumn?, row: Int) -> String? { name(row) }
    func tableViewSelectionDidChange(_: Notification) { fontChosen(families[table.selectedRow]) }
}

private final class FontTable: NSTableView {
    var close: () -> Void = {}
    var sideways: (Double) -> Void = { _ in }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 53, 76: close()
        case 123: sideways(-1)
        case 124: sideways(1)
        default: super.keyDown(with: event)
        }
    }
}

private final class SquareRow: NSTableRowView {
    override func drawSelection(in _: NSRect) {
        selected.setFill()
        bounds.fill()
    }
}

/// The system's slider is all round ends, and does not follow a handle of another size.
private final class SquareSlider: NSSlider {
    override class var cellClass: AnyClass? {
        get { SquareSliderCell.self }
        set {}
    }

    override func mouseDown(with event: NSEvent) { follow(event) }
    override func mouseDragged(with event: NSEvent) { follow(event) }

    private func follow(_ event: NSEvent) {
        let at = (convert(event.locationInWindow, from: nil).x - 4) / (bounds.width - 8)
        doubleValue = minValue + min(max(at, 0), 1) * (maxValue - minValue)
        sendAction(action, to: target)
    }
}

private final class SquareSliderCell: NSSliderCell {
    /// From one end of the bar to the other; the system's stops short of both.
    override func knobRect(flipped: Bool) -> NSRect {
        let bar = barRect(flipped: flipped), at = (doubleValue - minValue) / (maxValue - minValue)
        return NSRect(x: bar.minX + at * (bar.width - 8), y: bar.midY - 8, width: 8, height: 16)
    }

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let bar = NSRect(x: rect.minX, y: rect.midY - 1, width: rect.width, height: 2), knob = knobRect(flipped: flipped).midX
        selected.setFill()
        bar.fill()
        srgb(0x73FF9E).setFill()
        NSRect(x: bar.minX, y: bar.minY, width: max(0, knob - bar.minX), height: bar.height).fill()
    }

    override func drawKnob(_ rect: NSRect) {
        ink.setFill()
        rect.fill()
    }
}
