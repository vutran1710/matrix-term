// The one Metal-backed view of a window. Owns its tabs and panes, turns AppKit events into session calls,
// takes part in text input, and decides when a frame is drawn: only while something moves.
import AppKit
import GhosttyVt
import MatrixCore
import QuartzCore

final class TerminalView: NSView, NSTextInputClient, NSMenuItemValidation {
    static let defaultFontSize: CGFloat = 15  // the lab's

    private struct Tab {
        var tree: PaneTree
        var active: Int
    }

    let tabBar = TabBar()
    private let findBar = FindBar()
    /// The front pane's title, for the window.
    var titleChanged: (String) -> Void = { _ in }
    /// The last shell has ended. The status is the one it left.
    var allClosed: (Int32) -> Void = { _ in }

    private var tabs: [Tab] = []
    private var current = 0
    private var panes: [Int: Pane] = [:]
    /// Every shell still running, also those of panes already closed.
    private var running: [Int: TerminalSession] = [:]
    private var nextID = 1
    private var pane: Pane { panes[tabs[current].active]! }
    private var session: TerminalSession { pane.session }

    private let renderer: Renderer
    private let metalLayer = CAMetalLayer()
    private var link: CADisplayLink!

    private let world: World
    private let sound = GlitchSound()
    private let soundscape = Soundscape()
    /// Whether the first frame has been drawn, which starts the opening.
    private var hasOpened = false
    private let presets: [Motion.Preset: Motion]
    private var pace = World.Pace.moving
    private var lastDraw: CFTimeInterval = 0
    /// When a key last produced text, so its echo can be told from a program's output.
    private var lastTyped: CFTimeInterval = 0
    private var fontSize = TerminalView.defaultFontSize
    /// When the last key was pressed, until the first new picture after it is drawn.
    private var keyPressed: TimeInterval?

    init(size: NSSize) throws {
        presets = try Motion.load(from: resource("presets.json"))
        world = World(motion: presets[Self.presetInUse]!, agents: try AgentDeck())
        soundscape.prepare(rise: world.motion.boot / 1000)  // ready by the time the first frame is
        renderer = Renderer(font: Self.fontFamily, pixels: Self.defaultFontSize * (NSScreen.main?.backingScaleFactor ?? 2))
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        metalLayer.device = renderer.device
        metalLayer.pixelFormat = .bgra8Unorm
        // The window server never tears a window, so its own sync is enough. With ours on top, the frame that
        // shows a keystroke would queue behind the rain's last frame instead of replacing it.
        metalLayer.displaySyncEnabled = false
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2

        let first = try open(area: windowCells, opening: world.motion.boot)
        tabs = [Tab(tree: .pane(first.id), active: first.id)]
        world.arrange(scene())
        link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        tabBar.select = { [unowned self] in go(to: $0) }
        tabBar.newTab = { [unowned self] in newTab(nil) }
        tabBar.split = { [unowned self] in splitPane(nil) }
        findBar.find = { [unowned self] text, backwards in
            let r = await session.search(text, backwards: backwards)
            return r.count == 0 ? "no matches" : "\(r.index) of \(r.count)"
        }
        findBar.closed = { [unowned self] in endFind() }
        world.lastOutput = { [unowned self] in panes[$0]?.session.lastOutput ?? 0 }
        world.agents.needsPerson = { if !NSApp.isActive { NSApp.requestUserAttention(.criticalRequest) } }
        world.agents.toolFailed = { [unowned self] in glitch($0) }
        world.agents.changed = { [unowned self] in
            tabsChanged()
            redraw()
        }
        registerForDraggedTypes([.fileURL, .string])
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
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Tabs and panes

    /// The whole window in cells.
    private var windowCells: CellRect {
        let a = renderer.atlas, pad = 2 * Renderer.padding * scale
        return CellRect(x: 0, y: 0, width: max(2, Int(bounds.width * scale - pad) / a.cellWidth), height: max(1, Int(bounds.height * scale - pad) / a.cellHeight))
    }

    private func gridSize(_ area: CellRect) -> GridSize {
        GridSize(cols: max(2, area.width), rows: max(1, area.height), cellWidth: renderer.atlas.cellWidth, cellHeight: renderer.atlas.cellHeight)
    }

    /// Starts a shell in `folder`, or in the home folder.
    private func open(area: CellRect, opening: Double, in folder: String? = nil) throws -> Pane {
        let id = nextID
        nextID += 1
        let session = try TerminalSession(command: .login(integration: resource("shell"), agents: world.agents.folder, directory: folder), size: gridSize(area), handlers: .init(
            ready: { [weak self] in DispatchQueue.main.async { self?.snapshotReady(id) } },
            event: { [weak self] event in DispatchQueue.main.async { self?.handle(event, from: id) } },
            exited: { [weak self] status in DispatchQueue.main.async { self?.shellEnded(id, status) } }
        ))
        let pane = Pane(id: id, session: session, opening: opening)
        pane.area = area
        panes[id] = pane
        running[id] = session
        return pane
    }

    /// The current tab as the world draws it, with every pane sized to its share.
    private func scene() -> World.Scene {
        (world.cols, world.rows) = (windowCells.width, windowCells.height)
        let tab = tabs[current], (areas, lines) = tab.tree.layout(in: windowCells)
        for (id, area) in areas {
            panes[id]!.area = area
            panes[id]!.session.resize(gridSize(area))
        }
        return World.Scene(panes: tab.tree.ids.map { panes[$0]! }, lines: lines, active: panes[tab.active])
    }

    private func go(to index: Int, back: Bool? = nil, through box: CellRect? = nil) {
        guard tabs.indices.contains(index), index != current else { return }
        let back = back ?? (index < current)
        session.focus(false)
        current = index
        arrive(back: back, through: box)
    }

    /// Goes to the pane an agent runs in, through its window if that is on another tab.
    private func visit(_ window: AgentWindow) {
        guard let index = tabs.firstIndex(where: { $0.tree.ids.contains(window.pane) }) else { return }
        if index == current { return activate(window.pane) }
        tabs[index].active = window.pane
        go(to: index, back: false, through: window.box)
    }

    /// The current tab has become another one: catch up with its shells, then travel there.
    private func arrive(back: Bool, through box: CellRect? = nil) {
        endFind()
        marked = ""
        let scene = scene()
        scene.panes.forEach(collect)
        world.cross(to: scene, back: back, through: box)
        if world.motion.tab > 0, isVisible, isOn(Self.muteBackgroundKey) { soundscape.dive(seconds: world.motion.tab / 1000, back: back) }
        session.focus(isFocused)
        tabsChanged()
        redraw()
    }

    private func tabsChanged() {
        guard !tabs.isEmpty else { return }
        tabBar.show(tabs.map { tab in
            let title = panes[tab.active]!.title, agent = world.agents.window(for: tab.tree.ids)
            return (title: agent?.run.name ?? (title.isEmpty ? "shell" : title), state: agent?.state)
        }, current: current)
        titleChanged(pane.title)
    }

    private func activate(_ id: Int) {
        guard id != tabs[current].active else { return }
        endFind()
        setMarked("")
        session.focus(false)
        tabs[current].active = id
        session.focus(isFocused)
        world.arrange(scene())
        tabsChanged()
        redraw()
    }

    @objc func newTab(_: Any?) {
        guard let new = try? open(area: windowCells, opening: 0, in: session.folder) else { return NSSound.beep() }
        session.focus(false)
        tabs.append(Tab(tree: .pane(new.id), active: new.id))
        current = tabs.count - 1
        arrive(back: false)
    }

    @objc func splitPane(_: Any?) {
        let a = pane.area
        split(CGFloat(a.width) * cellSize.width > CGFloat(a.height) * cellSize.height * 1.1 ? .right : .down)
    }

    @objc func splitPaneDown(_: Any?) { split(.down) }

    private func split(_ direction: PaneTree.Direction) {
        let old = pane, room = direction == .right ? old.area.width >= 24 : old.area.height >= 8
        guard tabs[current].tree.ids.count < 4, room, let new = try? open(area: old.area, opening: world.motion.split, in: old.session.folder) else {
            return glitch(old.id)
        }
        old.session.focus(false)
        tabs[current].tree = tabs[current].tree.splitting(old.id, direction, adding: new.id)
        tabs[current].active = new.id
        world.arrange(scene())
        tabsChanged()
        redraw()
    }

    @objc func closePane(_: Any?) {
        let id = pane.id
        whenFree([id], "Close it?") { [unowned self] in remove(id) }
    }

    /// Runs `action`, after asking if that would end programs still running in these panes.
    private func whenFree(_ ids: [Int], _ question: String, action: @escaping () -> Void) {
        let programs = ids.compactMap { id in
            panes[id]?.session.foregroundProgram.map { world.agents.window(for: [id])?.run.name ?? $0 }
        }
        guard let first = programs.first else { return action() }
        let what = programs.count == 1 ? "\(first) is still running." : "\(programs.count) programs are still running: \(programs.joined(separator: ", "))."
        ask("\(what) \(question)", programs.count == 1 ? "Closing ends it, and work it has not saved is lost." : "Closing ends them, and work they have not saved is lost.",
            agree: "Close", then: action)
    }

    /// Calls `action` once nothing is running any more or the person agrees to end it.
    func whenAllFree(_ question: String, _ action: @escaping () -> Void) {
        whenFree(tabs.flatMap(\.tree.ids), question, action: action)
    }

    // MARK: Questions

    private var question: QuestionBox?

    func ask(_ text: String, _ detail: String, agree: String?, then action: @escaping () -> Void = {}) {
        endFind()
        closeSettings()
        dismissQuestion()
        let box = QuestionBox(text, detail, agree: agree) { [unowned self] agreed in
            dismissQuestion()
            if agreed { action() }
        }
        question = box
        addSubview(box)
        NSLayoutConstraint.activate([box.centerXAnchor.constraint(equalTo: centerXAnchor), box.centerYAnchor.constraint(equalTo: centerYAnchor)])
        window?.makeFirstResponder(box)
        world.isDimmed = true
        redraw()
    }

    private func dismissQuestion() {
        guard let question else { return }
        question.removeFromSuperview()
        self.question = nil
        world.isDimmed = false
        window?.makeFirstResponder(self)
        redraw()
    }

    /// Takes a pane off the screen and hangs up its shell. Closing the last one ends the app, through `allClosed`.
    private func remove(_ id: Int) {
        guard let index = tabs.firstIndex(where: { $0.tree.ids.contains(id) }) else { return }
        panes[id]!.session.close()
        world.agents.paneClosed(id)
        guard let rest = tabs[index].tree.removing(id) else {
            guard tabs.count > 1 else { return }  // the window closes when the shell has ended
            tabs.remove(at: index)
            if index == current {
                current = max(0, index - 1)
                arrive(back: true)
            } else {
                if index < current { current -= 1 }
                tabsChanged()
            }
            panes[id] = nil
            return
        }
        tabs[index].tree = rest
        if tabs[index].active == id { tabs[index].active = rest.ids[0] }
        panes[id] = nil
        if index == current { world.arrange(scene()) }
        session.focus(isFocused)
        tabsChanged()
        redraw()
    }

    private func shellEnded(_ id: Int, _ status: Int32) {
        running[id] = nil
        if running.isEmpty { allClosed(status) } else { remove(id) }
    }

    func closeAll() { running.values.forEach { $0.close() } }

    @objc func nextTab(_: Any?) { go(to: (current + 1) % tabs.count, back: false) }
    @objc func previousTab(_: Any?) { go(to: (current + tabs.count - 1) % tabs.count, back: true) }
    @objc func chooseTab(_ item: NSMenuItem) { go(to: item.tag) }

    @objc func nextPane(_: Any?) { stepPane(1) }
    @objc func previousPane(_: Any?) { stepPane(-1) }

    private func stepPane(_ d: Int) {
        let ids = tabs[current].tree.ids, at = ids.firstIndex(of: pane.id)!
        activate(ids[(at + d + ids.count) % ids.count])
    }

    private func handle(_ event: TerminalEvent, from id: Int) {
        guard let pane = panes[id] else { return }
        switch event {
        case .title(let title):
            pane.title = title
            tabsChanged()
        case .copy(let text): NSPasteboard.general.setText(text)
        case .bell:
            NSSound.beep()
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        case .agent(let message): world.agents.receive(message, from: id)
        case .commandEnded(let status):
            // 130 is Ctrl+C, which is a choice and not a failure.
            guard let status, status != 0, status != 130 else { return }
            glitch(id)
        }
    }

    /// Something failed in a pane. If that is out of sight, the pane in front shows it.
    private func glitch(_ id: Int) {
        let pane = world.scene.panes.first { $0.id == id } ?? self.pane
        pane.fail(at: world.time)
        if isVisible, isOn(Self.muteKey) { sound.play(strength: world.motion.err / 100) }
        redraw()
    }

    // MARK: Settings

    private var settings: SettingsBox?

    @objc func showSettings(_: Any?) {
        guard settings == nil else { return closeSettings() }
        endFind()
        dismissQuestion()
        let box = SettingsBox(font: Self.fontFamily, density: world.density, hue: UserDefaults.standard.object(forKey: Self.hueKey) as? Double ?? Palette.green, checksDaily: !UserDefaults.standard.bool(forKey: Updater.manualKey))
        box.fontChosen = { [unowned self] in
            UserDefaults.standard.set($0, forKey: Self.fontKey)
            setFont(fontSize)
        }
        box.densityChosen = { [unowned self] in
            UserDefaults.standard.set($0, forKey: Self.densityKey)
            applyLook()
        }
        box.hueChosen = { [unowned self] in
            UserDefaults.standard.set($0, forKey: Self.hueKey)
            applyLook()
        }
        box.checksDailyChosen = { UserDefaults.standard.set(!$0, forKey: Updater.manualKey) }
        box.closed = { [unowned self] in closeSettings() }
        settings = box
        addSubview(box)
        NSLayoutConstraint.activate([
            box.centerXAnchor.constraint(equalTo: centerXAnchor), box.centerYAnchor.constraint(equalTo: centerYAnchor),
            box.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -16), box.heightAnchor.constraint(lessThanOrEqualTo: heightAnchor, constant: -16),
        ])
        box.focus()
        redraw()
    }

    private func closeSettings() {
        guard let settings else { return }
        settings.removeFromSuperview()
        self.settings = nil
        window?.makeFirstResponder(self)
        redraw()
    }

    // MARK: Find

    @objc func find(_: Any?) {
        closeSettings()
        dismissQuestion()
        addSubview(findBar)
        placeFindBar()
        findBar.focus()
        world.isDimmed = true
        redraw()
    }

    @objc func findNext(_: Any?) { findBar.next(backwards: false) }
    @objc func findPrevious(_: Any?) { findBar.next(backwards: true) }

    private func endFind() {
        guard findBar.superview != nil else { return }
        findBar.removeFromSuperview()
        world.isDimmed = false
        session.endSearch()
        window?.makeFirstResponder(self)
    }

    /// In the middle of the window, or a quarter from the top or bottom when the match would be behind it there.
    private func placeFindBar() {
        guard findBar.superview != nil else { return }
        let size = findBar.frame.size, s = pane.shown, line = cellSize.height
        let rows = (0..<s.rows).filter { y in s.cells[y * s.cols..<(y + 1) * s.cols].contains { $0.flags.contains(.selected) } }
        let matches = rows.map { Renderer.padding + CGFloat(pane.area.y + $0) * line }
        func isClear(_ y: CGFloat) -> Bool { matches.allSatisfy { $0 + line * 2 < y || $0 - line > y + size.height } }
        let choices = [0.5, 0.25, 0.75].map { bounds.height * $0 - size.height / 2 }
        findBar.setFrameOrigin(NSPoint(x: ((bounds.width - size.width) / 2).rounded(), y: (choices.first(where: isClear) ?? choices[0]).rounded()))
    }

    // MARK: Drawing

    private var isVisible: Bool { window?.occlusionState.contains(.visible) ?? false }
    private var isFocused: Bool { window?.isKeyWindow ?? false && window?.firstResponder === self }

    private func snapshotReady(_ id: Int) {
        // While a pane is out of sight its mailbox stays full, which also stops its session from making more pictures.
        guard isVisible, let pane = panes[id], tabs[current].tree.ids.contains(id) else { return }
        collect(pane)
        redraw()
    }

    private func collect(_ pane: Pane) {
        guard let new = pane.session.takeSnapshot() else { return }
        pane.latest = new
        show(pane, typed: pane === self.pane && CACurrentMediaTime() - lastTyped < 0.25)
    }

    private func show(_ pane: Pane, typed: Bool) {
        guard var shown = pane.latest else { return }
        if pane === self.pane { shown.overlay(composing: marked) }
        world.show(shown, in: pane, typed: typed)
        if pane === self.pane { placeFindBar() }
    }

    /// Draws at once unless a frame has only just gone out; then the next refresh is soon enough.
    private func redraw() {
        guard isVisible else { return }
        pace = .moving
        link.isPaused = false
        if CACurrentMediaTime() - lastDraw > link.duration * 0.6 { draw() }
    }

    @objc private func tick() {
        world.scene.panes.forEach(collect)
        // A keystroke may have drawn between refreshes; a second frame for the same refresh would only queue up.
        if CACurrentMediaTime() - lastDraw > link.duration * 0.6 { draw() }
    }

    private func draw() {
        // The system takes no frames from a covered window, so asking for a buffer would stall for a second.
        guard isVisible else { return link.isPaused = true }
        guard !renderer.isBusy else { return }  // the display link tries again
        let now = CACurrentMediaTime()
        if !hasOpened {
            hasOpened = true
            world.open()
            if world.motion.boot > 0, isOn(Self.muteOpeningKey) { soundscape.open() }
        }
        pace = world.step(now - lastDraw)
        lastDraw = now
        hearRain()
        let pressed = keyPressed
        let measure: ((CFTimeInterval) -> Void)? = Stats.shared.flatMap { stats in
            pressed.map { pressed in { stats.key(at: pressed, shownAt: $0) } }
        }
        guard renderer.draw(world, into: metalLayer, focused: isFocused, presented: measure) else { return }
        keyPressed = nil
        // Rain alone is slow enough for 30 frames a second, and a still screen needs none.
        link.isPaused = pace == .still
        link.preferredFrameRateRange = pace == .ambient ? CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30) : .default
    }

    // MARK: Sound

    /// Sounds are on until someone turns them off.
    private func isOn(_ muteKey: String) -> Bool { !UserDefaults.standard.bool(forKey: muteKey) }

    private func toggle(_ muteKey: String) { UserDefaults.standard.set(isOn(muteKey), forKey: muteKey) }

    /// The rain is heard as strongly as it is seen, in the window being used. After two quiet minutes it falls
    /// silent, because playing sound would keep the Mac from going to sleep.
    private func hearRain() {
        let heard = isVisible && NSApp.isActive && window?.isKeyWindow == true && world.quiet < 120 && isOn(Self.muteBackgroundKey)
        soundscape.setRain(heard ? world.rain * world.arrival : 0)
    }

    // MARK: Look

    private static let presetKey = "preset", originalColorsKey = "originalColors", muteKey = "muteGlitch", muteOpeningKey = "muteOpening", muteBackgroundKey = "muteBackground", fontKey = "font", densityKey = "rainDensity", hueKey = "hue"

    /// nil is the built-in font.
    private static var fontFamily: String? { UserDefaults.standard.string(forKey: fontKey) }

    private static var chosenPreset: Motion.Preset { UserDefaults.standard.string(forKey: presetKey).flatMap(Motion.Preset.init) ?? .cinematic }

    private static var presetInUse: Motion.Preset {
        chosenPreset.adapted(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                             lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    private func applyLook() {
        world.motion = presets[Self.presetInUse]!
        world.density = UserDefaults.standard.object(forKey: Self.densityKey) as? Double ?? 1
        let new = Palette(hue: UserDefaults.standard.object(forKey: Self.hueKey) as? Double ?? Palette.green)
        renderer.tint = UserDefaults.standard.bool(forKey: Self.originalColorsKey) ? .original(new) : .world(new)
        if new != palette {
            palette = new
            renderer.palette = new
            tabBar.paint()
            findBar.paint()
            settings?.paint()
            tabsChanged()
        }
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

    @objc func toggleGlitchSound(_: Any?) { toggle(Self.muteKey) }

    @objc func toggleOpeningSound(_: Any?) {
        toggle(Self.muteOpeningKey)
        if !isOn(Self.muteOpeningKey) { soundscape.stopOpening() }
    }

    @objc func toggleBackgroundSound(_: Any?) {
        toggle(Self.muteBackgroundKey)
        world.wake()
        hearRain()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(choosePreset): item.state = item.title == Self.chosenPreset.rawValue ? .on : .off
        case #selector(toggleOriginalColors): item.state = UserDefaults.standard.bool(forKey: Self.originalColorsKey) ? .on : .off
        case #selector(toggleGlitchSound): item.state = isOn(Self.muteKey) ? .on : .off
        case #selector(toggleOpeningSound): item.state = isOn(Self.muteOpeningKey) ? .on : .off
        case #selector(toggleBackgroundSound): item.state = isOn(Self.muteBackgroundKey) ? .on : .off
        default: break
        }
        return true
    }

    // MARK: Size, font and focus

    private var scale: CGFloat { metalLayer.contentsScale }

    /// In points.
    private var cellSize: NSSize { NSSize(width: CGFloat(renderer.atlas.cellWidth) / scale, height: CGFloat(renderer.atlas.cellHeight) / scale) }

    private func fit() {
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        world.cell = SIMD2(Double(renderer.atlas.cellWidth), Double(renderer.atlas.cellHeight))
        guard !tabs.isEmpty else { return }
        world.arrange(scene())
        placeFindBar()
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
        renderer.setFont(Self.fontFamily, pixels: (fontSize * scale).rounded())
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
        hearRain()
        redraw()
    }

    @objc private func visibilityChanged() {
        if isVisible {
            world.scene.panes.forEach(collect)
            redraw()
        } else {
            link.isPaused = true
            hearRain()
        }
    }

    // MARK: Keyboard

    /// What the input system made of one key press, in the order it happened.
    private enum Outcome { case text(String), command }
    private var outcomes: [Outcome]?
    private var marked = ""

    override func keyDown(with event: NSEvent) {
        keyPressed = event.timestamp
        world.keyPressed()
        // Like the streak a key sends down its column: none where the preset has none, and one for a held key.
        if world.motion.drip > 0, !event.isARepeat, isOn(Self.muteBackgroundKey) { soundscape.key(isReturn: keyMap[event.keyCode] == GHOSTTY_KEY_ENTER) }
        world.agents.answered(in: pane.id)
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
        show(pane, typed: true)
        redraw()
    }

    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count) }
    func selectedRange() -> NSRange { NSRange(location: marked.utf16.count, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange _: NSRange, actualRange _: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for _: NSPoint) -> Int { NSNotFound }

    func firstRect(forCharacterRange _: NSRange, actualRange _: NSRangePointer?) -> NSRect {
        let cell = cellSize, at = pane.shown.cursor, area = pane.area
        let rect = NSRect(x: Renderer.padding + CGFloat(area.x + (at?.x ?? 0)) * cell.width, y: Renderer.padding + CGFloat(area.y + (at?.y ?? 0)) * cell.height,
                          width: cell.width, height: cell.height)
        return window?.convertToScreen(convert(rect, to: nil)) ?? rect
    }

    // MARK: Mouse

    private var autoscroll: Timer?
    private var wheel: CGFloat = 0

    private func point(_ event: NSEvent) -> GridPoint {
        let p = convert(event.locationInWindow, from: nil)
        return GridPoint(x: (p.x - Renderer.padding) * scale - Double(pane.area.x) * world.cell.x,
                         y: (p.y - Renderer.padding) * scale - Double(pane.area.y) * world.cell.y)
    }

    /// The cell of the window's grid under the pointer.
    private func windowCell(_ point: NSPoint) -> (x: Int, y: Int) {
        let p = convert(point, from: nil)
        return (Int(((p.x - Renderer.padding) * scale / world.cell.x).rounded(.down)), Int(((p.y - Renderer.padding) * scale / world.cell.y).rounded(.down)))
    }

    /// Mouse events go to the active pane, so a press or a turn of the wheel elsewhere has to move there first.
    private func activatePane(under event: NSEvent) {
        let (x, y) = windowCell(event.locationInWindow)
        if let hit = world.scene.panes.first(where: { $0.area.contains(x: x, y: y) }) { activate(hit.id) }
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
        closeSettings()
        window?.makeFirstResponder(self)
        let (x, y) = windowCell(event.locationInWindow)
        if let agent = world.agents.window(atX: x, y: y) { return visit(agent) }
        activatePane(under: event)
        world.clicked(x: x, y: y)
        redraw()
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
        autoscroll = .scheduledTimer(withTimeInterval: 0.03, repeats: true) { [session] _ in session.autoscroll(at: at, rectangle: rectangle) }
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
        if let settings, settings.frame.contains(convert(event.locationInWindow, from: nil)) { return NSCursor.arrow.set() }
        world.wake()
        moved(nil, event)
        guard event.modifierFlags.contains(.command) else { return NSCursor.iBeam.set() }
        let at = point(event)
        Task { (await session.link(at: at) == nil ? NSCursor.iBeam : NSCursor.pointingHand).set() }
    }

    override func scrollWheel(with event: NSEvent) {
        world.wake()
        if event.phase == .began { wheel = 0 }
        if event.momentumPhase.isEmpty { activatePane(under: event) }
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
        if let text = NSPasteboard.general.terminalText { paste(text, into: pane) }
    }

    private func paste(_ text: String, into pane: Pane) {
        Task {
            guard await pane.session.pasteRunsLines(text) else { return pane.session.paste(text) }
            let lines = text.split(whereSeparator: \.isNewline).count
            ask(lines == 1 ? "Paste and run this line?" : "Paste \(lines) lines?",
                "The program in this pane acts on every line as soon as it arrives.", agree: "Paste") { pane.session.paste(text) }
        }
    }

    // MARK: Dropping files

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { info.draggingPasteboard.terminalText == nil ? [] : .copy }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        guard let text = info.draggingPasteboard.terminalText else { return false }
        let (x, y) = windowCell(info.draggingLocation)
        if let target = world.scene.panes.first(where: { $0.area.contains(x: x, y: y) }) { activate(target.id) }
        window?.makeKey()
        paste(text, into: pane)
        return true
    }

    override func selectAll(_: Any?) { session.selectAll() }
    @objc func clearScreen(_: Any?) {
        if !pane.shown.alternateScreen { pane.clear(at: world.time, motion: world.motion) }
        session.clear()
    }
}

extension NSPasteboard {
    /// Files as their paths, ready for a shell prompt; anything else as its text.
    var terminalText: String? {
        let files = readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return files.isEmpty ? string(forType: .string) : files.map { shellEscaped($0.path) + " " }.joined()
    }

    func setText(_ text: String) {
        clearContents()
        setString(text, forType: .string)
    }
}
