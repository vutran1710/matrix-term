// The strips around the terminal, in the lab's look: the tabs in the title bar and the find bar.
import AppKit
import MatrixCore

/// The colours of everything around the terminal. Set by TerminalView, which then has the views paint themselves again.
@MainActor var palette = Palette()

/// A colour of the design, in the chosen hue.
@MainActor func shade(_ hex: Int) -> NSColor {
    NSColor(palette.color(RGB(UInt8(hex >> 16 & 255), UInt8(hex >> 8 & 255), UInt8(hex & 255))))
}

@MainActor var ink: NSColor { shade(0xD6FFE8) }
@MainActor var muted: NSColor { shade(0x7FA891) }
@MainActor var selected: NSColor { shade(0x12301F) }

extension NSColor {
    convenience init(_ c: RGB) { self.init(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1) }
}

extension NSView {
    /// The frame and ground that all boxes over the terminal share.
    func paintBox() {
        wantsLayer = true
        layer?.backgroundColor = shade(0x07130D).cgColor
        layer?.borderColor = shade(0x1D5A38).cgColor
        layer?.borderWidth = 1
    }
}

final class BarButton: NSButton {
    private let run: () -> Void
    private var shown: (title: String, selected: Bool, help: String, mark: NSColor?)!

    init(_ title: String, selected isSelected: Bool = false, help: String, mark: NSColor? = nil, _ run: @escaping () -> Void) {
        self.run = run
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        refusesFirstResponder = true  // typing always goes to the terminal
        target = self
        action = #selector(pressed)
        heightAnchor.constraint(equalToConstant: 24).isActive = true
        show(title, selected: isSelected, help: help, mark: mark)
    }

    func show(_ title: String, selected isSelected: Bool, help: String, mark: NSColor? = nil) {
        shown = (title, isSelected, help, mark)
        let shorten = NSMutableParagraphStyle()
        // The end of a path is what tells folders apart.
        shorten.lineBreakMode = title.hasPrefix("~") || title.hasPrefix("/") ? .byTruncatingHead : .byTruncatingTail
        shorten.alignment = .center
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), text = NSMutableAttributedString()
        if let mark { text.append(NSAttributedString(string: "■ ", attributes: [.font: font, .foregroundColor: mark])) }
        text.append(NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: isSelected ? ink : muted]))
        text.addAttribute(.paragraphStyle, value: shorten, range: NSRange(location: 0, length: text.length))
        attributedTitle = text
        layer?.backgroundColor = isSelected ? selected.cgColor : nil
        toolTip = help
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: ceil(attributedTitle.size().width) + 24, height: 24) }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func paint() { show(shown.title, selected: shown.selected, help: shown.help, mark: shown.mark) }

    @objc private func pressed() { run() }
}

final class TabBar: NSView {
    var select: (Int) -> Void = { _ in }
    var newTab: () -> Void = {}
    var split: () -> Void = {}
    var update: () -> Void = {}
    private let tabs = NSStackView(), actions = NSStackView()
    private lazy var updateButton = BarButton("Update", selected: true, help: "") { [unowned self] in update() }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 32))
        for stack in [tabs, actions] {
            stack.spacing = 4
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            stack.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        tabs.distribution = .fillEqually  // so every tab stays reachable when space runs out
        NSLayoutConstraint.activate([
            tabs.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            tabs.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -8),
            actions.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
        updateButton.isHidden = true
        actions.addArrangedSubview(updateButton)
        actions.addArrangedSubview(BarButton("New tab", help: "New tab (⌘T)") { [unowned self] in newTab() })
        actions.addArrangedSubview(BarButton("Split", help: "Split pane (⌘D)") { [unowned self] in split() })
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func paint() { actions.arrangedSubviews.forEach { ($0 as? BarButton)?.paint() } }

    /// The button for a newer version, or nil for none.
    func showUpdate(_ update: (text: String, help: String)?) {
        updateButton.isHidden = update == nil
        if let update { updateButton.show(update.text, selected: true, help: update.help) }
    }

    /// A tab with an agent carries a small square in the colour of its state.
    func show(_ items: [(title: String, state: AgentRun.State?)], current: Int) {
        tabs.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, (title, state)) in items.enumerated() {
            // Shells announce "user@host:folder"; the folder is what tells tabs apart.
            let name = title.replacing(#/^[^@\s]+@[^:\s]+:/#, with: "")
            let tab = BarButton(name.isEmpty ? title : name, selected: i == current, help: (state.map { "\(title), \(AgentPanel.label($0))" } ?? title) + (i < 9 ? " (⌘\(i + 1))" : ""), mark: state.map(color)) { [unowned self] in select(i) }
            tab.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            tab.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
            tabs.addArrangedSubview(tab)
        }
    }
}

/// A question in the middle of the window. Return agrees, Escape does not. Without a word for agreeing it is a message.
final class QuestionBox: NSView {
    private let answer: (Bool) -> Void

    init(_ question: String, _ detail: String, agree: String?, answer: @escaping (Bool) -> Void) {
        self.answer = answer
        super.init(frame: .zero)
        paintBox()
        func label(_ text: String, _ size: CGFloat, _ color: NSColor) -> NSTextField {
            let l = NSTextField(wrappingLabelWithString: text)
            l.font = .monospacedSystemFont(ofSize: size, weight: .regular)
            l.textColor = color
            l.isSelectable = false
            l.preferredMaxLayoutWidth = 400
            return l
        }
        let buttons = NSStackView(views: (agree == nil ? [] : [BarButton("Cancel  esc", help: "Cancel (Escape)") { answer(false) }]) + [
            BarButton("\(agree ?? "OK")  ⏎", selected: true, help: "\(agree ?? "OK") (Return)") { answer(true) },
        ])
        let all = NSStackView(views: [label(question, 15, ink), label(detail, 12, muted), buttons])
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 10
        all.setCustomSpacing(18, after: all.arrangedSubviews[1])
        all.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 16, right: 20)
        all.translatesAutoresizingMaskIntoConstraints = false
        addSubview(all)
        NSLayoutConstraint.activate([
            all.leadingAnchor.constraint(equalTo: leadingAnchor), all.trailingAnchor.constraint(equalTo: trailingAnchor),
            all.topAnchor.constraint(equalTo: topAnchor), all.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: 440),
        ])
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: answer(true)
        case 53: answer(false)
        default: break  // nothing typed here may reach the terminal behind it
        }
    }

    // Clicks beside the buttons must not fall through to the terminal either.
    override func mouseDown(with _: NSEvent) {}
}

@MainActor private func color(_ state: AgentRun.State) -> NSColor {
    switch state {
    case .working, .thinking, .finished: shade(0x73FF9E)
    case .quiet, .ready: muted
    case .waiting: .white
    case .failed: shade(0xFF5447)
    }
}

final class FindBar: NSView, NSTextFieldDelegate {
    /// Called with the text and whether to walk back towards newer matches. Returns the text for the counter.
    var find: (String, Bool) async -> String = { _, _ in "" }
    var closed: () -> Void = {}
    private let field = NSTextField(), count = NSTextField(labelWithString: "")

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 440, height: 52))
        paint()
        field.frame = NSRect(x: 16, y: 15, width: 310, height: 21)
        field.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        field.focusRingType = .none
        field.isBezeled = false  // the system's own field styles are all rounded
        field.drawsBackground = false
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.placeholderString = "Find"
        field.delegate = self
        count.frame = NSRect(x: 336, y: 17, width: 92, height: 17)
        count.alignment = .right
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        addSubview(field)
        addSubview(count)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func paint() {
        paintBox()
        field.textColor = ink
        count.textColor = muted
    }

    func focus() { window?.makeFirstResponder(field) }

    func next(backwards: Bool) {
        let text = field.stringValue
        guard !text.isEmpty else { return count.stringValue = "" }
        Task { count.stringValue = await find(text, backwards) }
    }

    func controlTextDidChange(_: Notification) { next(backwards: false) }

    func control(_: NSControl, textView _: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(insertNewline(_:)): next(backwards: NSEvent.modifierFlags.contains(.shift))
        case #selector(cancelOperation(_:)): closed()
        default: return false
        }
        return true
    }
}
