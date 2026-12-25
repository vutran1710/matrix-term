// The one Metal-backed view of a window. Turns AppKit events into session calls, takes part in text
// input (including Vietnamese), and decides when a frame is drawn: only while something moves.
import AppKit
import GhosttyVt
import MatrixCore
import QuartzCore

final class TerminalView: NSView, NSTextInputClient, NSMenuItemValidation {
    static let defaultFontSize: CGFloat = 15  // the lab's

    private(set) var session: TerminalSession!
    private let renderer: Renderer
    private let metalLayer = CAMetalLayer()
    private var link: CADisplayLink!

    private let world: World
    private let presets: [Motion.Preset: Motion]
    private var snapshot = Snapshot()
    private var pace = World.Pace.moving
    private var lastDraw: CFTimeInterval = 0
    /// When a key last produced text, so its echo can be told from a program's output.
    private var lastTyped: CFTimeInterval = 0
    private var fontSize = TerminalView.defaultFontSize
    /// When the last key was pressed, until the first new picture after it is drawn.
    private var keyPressed: TimeInterval?

    init(event: @escaping @MainActor (TerminalEvent) -> Void, exited: @escaping @MainActor (Int32) -> Void) throws {
        presets = try Motion.load(from: resource("presets.json"))
        world = World(motion: presets[Self.presetInUse]!)
        renderer = Renderer(fontPixels: Self.defaultFontSize * (NSScreen.main?.backingScaleFactor ?? 2))
        super.init(frame: NSRect(x: 0, y: 0, width: 960, height: 620))
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        metalLayer.device = renderer.device
        metalLayer.pixelFormat = .bgra8Unorm
        // The window server never tears a window, so its own sync is enough. With ours on top, the frame that
        // shows a keystroke would queue behind the rain's last frame instead of replacing it.
        metalLayer.displaySyncEnabled = false
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2

        session = try TerminalSession(command: .login(), size: gridSize, handlers: .init(
            ready: { [weak self] in DispatchQueue.main.async { self?.snapshotReady() } },
            event: { e in DispatchQueue.main.async { MainActor.assumeIsolated { event(e) } } },
            exited: { status in DispatchQueue.main.async { MainActor.assumeIsolated { exited(status) } } }
        ))
        link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        applyLook()
        for (center, name) in [(NSWorkspace.shared.notificationCenter, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification),
                               (NotificationCenter.default, Notification.Name.NSProcessInfoPowerStateDidChange)] {
            center.addObserver(self, selector: #selector(systemWishesChanged), name: name, object: nil)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer { metalLayer }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Drawing

    private var isVisible: Bool { window?.occlusionState.contains(.visible) ?? false }
    private var isFocused: Bool { window?.isKeyWindow ?? false && window?.firstResponder === self }

    private func snapshotReady() {
        // While hidden the mailbox stays full, which also stops the session from making more pictures.
        guard isVisible else { return }
        collect()
        redraw()
    }

    private func collect() {
        guard let new = session.takeSnapshot() else { return }
        snapshot = new
        show(typed: CACurrentMediaTime() - lastTyped < 0.25)
    }

    private func show(typed: Bool) {
        guard snapshot.cols > 0 else { return }
        var shown = snapshot
        shown.overlay(composing: marked)
        world.show(shown, typed: typed, cellHeight: Double(renderer.atlas.cellHeight), cellWidth: Double(renderer.atlas.cellWidth))
    }

    /// Draws at once unless a frame has only just gone out; then the next refresh is soon enough.
    private func redraw() {
        guard isVisible else { return }
        pace = .moving
        link.isPaused = false
        if CACurrentMediaTime() - lastDraw > link.duration * 0.6 { draw() }
    }

    @objc private func tick() {
        collect()
        // A keystroke may have drawn between refreshes; a second frame for the same refresh would only queue up.
        if CACurrentMediaTime() - lastDraw > link.duration * 0.6 { draw() }
    }

    private func draw() {
        guard snapshot.cols > 0, !renderer.isBusy else { return }  // the display link tries again
        let now = CACurrentMediaTime()
        pace = world.step(now - lastDraw)
        lastDraw = now
        let pressed = keyPressed
        let measure: ((CFTimeInterval) -> Void)? = Stats.shared.flatMap { stats in
            pressed.map { pressed in { stats.key(at: pressed, shownAt: $0) } }
        }
        guard renderer.draw(world, snapshot, into: metalLayer, focused: isFocused, presented: measure) else { return }
        keyPressed = nil
        // Rain alone is slow enough for 30 frames a second, and a still screen needs none.
        link.isPaused = pace == .still
        link.preferredFrameRateRange = pace == .ambient ? CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30) : .default
    }

    // MARK: Look

    private static let presetKey = "preset", originalColorsKey = "originalColors"

    private static var chosenPreset: Motion.Preset { UserDefaults.standard.string(forKey: presetKey).flatMap(Motion.Preset.init) ?? .cinematic }

    private static var presetInUse: Motion.Preset {
        chosenPreset.adapted(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                             lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    private func applyLook() {
        world.motion = presets[Self.presetInUse]!
        renderer.tint = UserDefaults.standard.bool(forKey: Self.originalColorsKey) ? .original : .world
        redraw()
    }

    @objc private func systemWishesChanged() { DispatchQueue.main.async { [self] in applyLook() } }

    @objc func choosePreset(_ item: NSMenuItem) {
        UserDefaults.standard.set(item.title, forKey: Self.presetKey)
        applyLook()
    }

    @objc func toggleOriginalColors(_: Any?) {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: Self.originalColorsKey), forKey: Self.originalColorsKey)
        applyLook()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(choosePreset): item.state = item.title == Self.chosenPreset.rawValue ? .on : .off
        case #selector(toggleOriginalColors): item.state = UserDefaults.standard.bool(forKey: Self.originalColorsKey) ? .on : .off
        default: break
        }
        return true
    }

    // MARK: Size, font and focus

    private var scale: CGFloat { metalLayer.contentsScale }

    private var gridSize: GridSize {
        let a = renderer.atlas, pad = 2 * Renderer.padding * scale
        return GridSize(cols: max(2, Int(bounds.width * scale - pad) / a.cellWidth), rows: max(1, Int(bounds.height * scale - pad) / a.cellHeight),
                        cellWidth: a.cellWidth, cellHeight: a.cellHeight)
    }

    /// The smallest step of a window resize that adds a cell, in points.
    var cellSize: NSSize { NSSize(width: CGFloat(renderer.atlas.cellWidth) / scale, height: CGFloat(renderer.atlas.cellHeight) / scale) }

    private func fit() {
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        session?.resize(gridSize)
        redraw()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
        if inLiveResize { draw() }
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        metalLayer.presentsWithTransaction = true  // the picture and the window edge move together
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        metalLayer.presentsWithTransaction = false
        redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let new = window?.backingScaleFactor, new != scale else { return }
        metalLayer.contentsScale = new
        setFont(fontSize)
    }

    private func setFont(_ size: CGFloat) {
        fontSize = min(max(size, 7), 48)
        renderer.setFont(pixels: (fontSize * scale).rounded())
        fit()
    }

    @objc func biggerText(_: Any?) { setFont(fontSize + 1) }
    @objc func smallerText(_: Any?) { setFont(fontSize - 1) }
    @objc func actualSizeText(_: Any?) { setFont(Self.defaultFontSize) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.addObserver(self, selector: #selector(focusChanged), name: name, object: window)
        }
        center.addObserver(self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    @objc private func focusChanged() {
        session.focus(window?.isKeyWindow ?? false)
        redraw()
    }

    @objc private func visibilityChanged() {
        if isVisible {
            collect()
            redraw()
        } else {
            link.isPaused = true
        }
    }

    // MARK: Keyboard

    /// What the input system made of one key press, in the order it happened.
    private enum Outcome { case text(String), command }
    private var outcomes: [Outcome]?
    private var marked = ""

    override func keyDown(with event: NSEvent) {
        keyPressed = event.timestamp
        world.wake()
        if keyMap[event.keyCode] == GHOSTTY_KEY_ENTER {
            world.submitLine()
            lastTyped = 0
        } else {
            lastTyped = CACurrentMediaTime()
        }
        NSCursor.setHiddenUntilMouseMoves(true)
        let action = event.isARepeat ? GHOSTTY_KEY_ACTION_REPEAT : GHOSTTY_KEY_ACTION_PRESS
        // Control and Alt combinations belong to the program, not to Cocoa's text shortcuts.
        if marked.isEmpty, event.modifierFlags.contains(.control) || event.isLeftOption {
            session.key(event.keyInput(action: action))
            return
        }
        let wasComposing = !marked.isEmpty
        outcomes = []
        interpretKeyEvents([event])
        for outcome in outcomes ?? [] {
            switch outcome {
            case .text(let text):
                if !wasComposing, text == event.characters { session.key(event.keyInput(action: action)) } else { session.insert(text) }
            case .command:
                var input = event.keyInput(action: action)
                input.text = ""
                session.key(input)
            }
        }
        outcomes = nil
    }

    override func keyUp(with event: NSEvent) {
        if marked.isEmpty { session.key(event.keyInput(action: GHOSTTY_KEY_ACTION_RELEASE)) }
    }

    override func doCommand(by _: Selector) {
        outcomes?.append(.command)
    }

    func insertText(_ string: Any, replacementRange _: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        setMarked("")
        guard !text.isEmpty else { return }
        // Outside a key press this is the emoji picker or dictation.
        if outcomes == nil { session.insert(text) } else { outcomes?.append(.text(text)) }
    }

    func setMarkedText(_ string: Any, selectedRange _: NSRange, replacementRange _: NSRange) {
        setMarked((string as? NSAttributedString)?.string ?? string as? String ?? "")
    }

    func unmarkText() { setMarked("") }

    private func setMarked(_ text: String) {
        guard text != marked else { return }
        marked = text
        show(typed: true)
        redraw()
    }

    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count) }
    func selectedRange() -> NSRange { NSRange(location: marked.utf16.count, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange _: NSRange, actualRange _: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for _: NSPoint) -> Int { NSNotFound }

    func firstRect(forCharacterRange _: NSRange, actualRange _: NSRangePointer?) -> NSRect {
        let cell = cellSize, at = snapshot.cursor
        let rect = NSRect(x: Renderer.padding + CGFloat(at?.x ?? 0) * cell.width, y: Renderer.padding + CGFloat(at?.y ?? 0) * cell.height,
                          width: cell.width, height: cell.height)
        return window?.convertToScreen(convert(rect, to: nil)) ?? rect
    }

    // MARK: Mouse

    private var autoscroll: Timer?
    private var wheel: CGFloat = 0

    private func point(_ event: NSEvent) -> GridPoint {
        let p = convert(event.locationInWindow, from: nil)
        return GridPoint(x: (p.x - Renderer.padding) * scale, y: (p.y - Renderer.padding) * scale)
    }

    private func down(_ button: TerminalSession.MouseButton, _ event: NSEvent) {
        session.mouseDown(button, at: point(event), mods: event.ghosttyMods, bypass: event.modifierFlags.contains(.shift),
                          repeatInterval: NSEvent.doubleClickInterval)
    }

    private func moved(_ button: TerminalSession.MouseButton?, _ event: NSEvent) {
        session.mouseMoved(button, to: point(event), mods: event.ghosttyMods, bypass: event.modifierFlags.contains(.shift),
                           rectangle: event.modifierFlags.contains(.option))
    }

    private func up(_ button: TerminalSession.MouseButton, _ event: NSEvent) {
        session.mouseUp(button, at: point(event), mods: event.ghosttyMods, bypass: event.modifierFlags.contains(.shift))
    }

    override func mouseDown(with event: NSEvent) {
        guard event.modifierFlags.contains(.command) else { return down(.left, event) }
        let at = point(event)
        Task { if let url = await session.link(at: at) { NSWorkspace.shared.open(url) } }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !event.modifierFlags.contains(.command) else { return }
        moved(.left, event)
        autoscroll?.invalidate()
        autoscroll = nil
        guard !bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        let at = point(event), rectangle = event.modifierFlags.contains(.option)
        autoscroll = .scheduledTimer(withTimeInterval: 0.03, repeats: true) { [session] _ in session!.autoscroll(at: at, rectangle: rectangle) }
    }

    override func mouseUp(with event: NSEvent) {
        autoscroll?.invalidate()
        autoscroll = nil
        if !event.modifierFlags.contains(.command) { up(.left, event) }
    }

    override func rightMouseDown(with event: NSEvent) { down(.right, event) }
    override func rightMouseDragged(with event: NSEvent) { moved(.right, event) }
    override func rightMouseUp(with event: NSEvent) { up(.right, event) }
    override func otherMouseDown(with event: NSEvent) { down(.middle, event) }
    override func otherMouseDragged(with event: NSEvent) { moved(.middle, event) }
    override func otherMouseUp(with event: NSEvent) { up(.middle, event) }

    override func mouseMoved(with event: NSEvent) {
        world.wake()
        moved(nil, event)
        guard event.modifierFlags.contains(.command) else { return NSCursor.iBeam.set() }
        let at = point(event)
        Task { (await session.link(at: at) == nil ? NSCursor.iBeam : NSCursor.pointingHand).set() }
    }

    override func scrollWheel(with event: NSEvent) {
        world.wake()
        if event.phase == .began { wheel = 0 }
        wheel += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / cellSize.height : event.scrollingDeltaY * 3
        let lines = wheel.rounded(.towardZero)
        guard lines != 0 else { return }
        wheel -= lines
        session.scroll(lines: -Int(lines), at: point(event), mods: event.ghosttyMods)
    }

    // MARK: Menu commands

    @objc func copy(_: Any?) {
        Task { if let text = await session.selectedText() { NSPasteboard.general.setText(text) } }
    }

    @objc func paste(_: Any?) {
        if let text = NSPasteboard.general.string(forType: .string) { session.paste(text) }
    }

    override func selectAll(_: Any?) { session.selectAll() }
    @objc func clearScreen(_: Any?) {
        if !snapshot.alternateScreen { world.clear() }
        session.clear()
    }
}

extension NSPasteboard {
    func setText(_ text: String) {
        clearContents()
        setString(text, forType: .string)
    }
}
