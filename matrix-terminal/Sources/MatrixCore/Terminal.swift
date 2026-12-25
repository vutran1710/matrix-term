// One libghostty-vt terminal: bytes in, snapshots out, plus selection, links and input encoding.
// Not thread-safe; TerminalSession owns it on a serial queue. No PTY and no drawing here.
import Foundation
import GhosttyVt

public struct GridSize: Equatable, Sendable {
    public var cols, rows, cellWidth, cellHeight: Int
    public init(cols: Int, rows: Int, cellWidth: Int = 9, cellHeight: Int = 21) {
        (self.cols, self.rows, self.cellWidth, self.cellHeight) = (cols, rows, cellWidth, cellHeight)
    }
}

/// A pointer position in pixels from the top left of the grid.
public struct GridPoint: Equatable, Sendable {
    public var x, y: Double
    public init(x: Double, y: Double) { (self.x, self.y) = (x, y) }
}

public struct KeyInput: Sendable {
    public var key: GhosttyKey
    public var action: GhosttyKeyAction
    public var mods: GhosttyMods
    /// Modifiers already spent on producing `text`, such as Shift for a capital.
    public var consumed: GhosttyMods
    public var text: String
    public var unshifted: UInt32
    public init(key: GhosttyKey, action: GhosttyKeyAction, mods: GhosttyMods, consumed: GhosttyMods = 0,
                text: String = "", unshifted: UInt32 = 0) {
        (self.key, self.action, self.mods) = (key, action, mods)
        (self.consumed, self.text, self.unshifted) = (consumed, text, unshifted)
    }
}

public enum TerminalEvent: Sendable {
    case title(String)
    case bell
    case copy(String)
    /// A command ended, as told by shells that mark their prompts. nil when the shell gave no status.
    case commandEnded(status: Int32?)
    case agent(AgentMessage)
}

public final class Terminal {
    public private(set) var size: GridSize
    /// Bytes the terminal wants sent to the program, such as replies to queries.
    public var onReply: (Data) -> Void = { _ in }
    public var onEvent: (TerminalEvent) -> Void = { _ in }
    /// True from the moment a program holds the screen (synchronized output) until it lets go.
    public private(set) var isHeld = false
    /// Counts holds, so a timeout can tell its own hold from a later one.
    public private(set) var holdCount = 0

    private let vt: GhosttyTerminal
    private let render: GhosttyRenderState
    private var rowIterator: GhosttyRenderStateRowIterator?
    private var rowCells: GhosttyRenderStateRowCells?
    private let keyEncoder: GhosttyKeyEncoder
    private let keyEvent: GhosttyKeyEvent
    private let mouseEncoder: GhosttyMouseEncoder
    private let mouseEvent: GhosttyMouseEvent
    private let gesture: GhosttySelectionGesture
    private let press, drag, release, tick: GhosttySelectionGestureEvent
    private var search: GhosttySearch?
    private var frame = Snapshot()
    private var clusterIDs: [String: GlyphID] = [:]

    public init(size: GridSize, scrollbackBytes: Int = 64 << 20) {
        func make<T>(_ body: (UnsafeMutablePointer<T?>) -> GhosttyResult) -> T {
            var out: T?
            guard body(&out) == GHOSTTY_SUCCESS, let out else { fatalError("libghostty-vt could not allocate") }
            return out
        }
        self.size = size
        vt = make { ghostty_terminal_new(nil, $0, UInt16(size.cols), UInt16(size.rows)) }
        render = make { ghostty_render_state_new(nil, $0) }
        rowIterator = make { ghostty_render_state_row_iterator_new(nil, $0) }
        rowCells = make { ghostty_render_state_row_cells_new(nil, $0) }
        keyEncoder = make { ghostty_key_encoder_new(nil, $0) }
        keyEvent = make { ghostty_key_event_new(nil, $0) }
        mouseEncoder = make { ghostty_mouse_encoder_new(nil, $0) }
        mouseEvent = make { ghostty_mouse_event_new(nil, $0) }
        gesture = make { ghostty_selection_gesture_new(nil, $0) }
        press = make { ghostty_selection_gesture_event_new(nil, $0, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_PRESS) }
        drag = make { ghostty_selection_gesture_event_new(nil, $0, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_DRAG) }
        release = make { ghostty_selection_gesture_event_new(nil, $0, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_RELEASE) }
        tick = make { ghostty_selection_gesture_event_new(nil, $0, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_AUTOSCROLL_TICK) }

        set(GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, scrollbackBytes)
        set(GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, Theme.foreground.c)
        set(GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, Theme.background.c)
        set(GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, Theme.cursor.c)
        // Without grapheme clustering a flag or family emoji would be split over several cells.
        set(GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, GhosttyTerminalModeConfig(mode: ghostty_mode_new(2027, false), value: true))
        set(GHOSTTY_TERMINAL_OPT_MODE, GhosttyTerminalModeConfig(mode: ghostty_mode_new(2027, false), value: true))
        installCallbacks()
        resize(size)
    }

    deinit {
        ghostty_search_free(search)
        ghostty_selection_gesture_free(gesture, vt)
        [press, drag, release, tick].forEach(ghostty_selection_gesture_event_free)
        ghostty_mouse_event_free(mouseEvent)
        ghostty_mouse_encoder_free(mouseEncoder)
        ghostty_key_event_free(keyEvent)
        ghostty_key_encoder_free(keyEncoder)
        ghostty_render_state_row_cells_free(rowCells)
        ghostty_render_state_row_iterator_free(rowIterator)
        ghostty_render_state_free(render)
        ghostty_terminal_free(vt)
    }

    // MARK: Bytes and size

    public func write(_ bytes: UnsafeBufferPointer<UInt8>) {
        ghostty_terminal_vt_write(vt, bytes.baseAddress, bytes.count)
    }

    public func write(_ text: String) {
        Array(text.utf8).withUnsafeBufferPointer(write)
    }

    public func resize(_ new: GridSize) {
        size = new
        ghostty_terminal_resize(vt, UInt16(new.cols), UInt16(new.rows), UInt32(new.cellWidth), UInt32(new.cellHeight))
        var s = GhosttyMouseEncoderSize()
        s.size = MemoryLayout<GhosttyMouseEncoderSize>.size
        s.screen_width = UInt32(new.cols * new.cellWidth)
        s.screen_height = UInt32(new.rows * new.cellHeight)
        s.cell_width = UInt32(new.cellWidth)
        s.cell_height = UInt32(new.cellHeight)
        ghostty_mouse_encoder_set(mouseEncoder, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &s)
        var once = true
        ghostty_mouse_encoder_set(mouseEncoder, GHOSTTY_MOUSE_ENCODER_OPT_TRACK_LAST_CELL, &once)
    }

    /// Ends a hold the program never released.
    public func releaseHold() {
        set(GHOSTTY_TERMINAL_OPT_MODE, GhosttyTerminalModeConfig(mode: ghostty_mode_new(2026, false), value: false))
        isHeld = false
    }

    /// Wipes the screen and its history.
    public func clear() {
        write("\u{1b}[H\u{1b}[2J\u{1b}[3J")
    }

    /// Does a small piece of the work of compressing history. Returns whether there is more to do.
    public func compressHistory() -> Bool {
        var result = GHOSTTY_TERMINAL_COMPRESSION_RESULT_COMPLETE
        ghostty_terminal_compress(vt, GHOSTTY_TERMINAL_COMPRESSION_MODE_INCREMENTAL, &result)
        return result == GHOSTTY_TERMINAL_COMPRESSION_RESULT_PENDING
    }

    // MARK: Snapshot

    /// The screen as it should be drawn. During a hold this stays the last finished frame.
    public func snapshot() -> Snapshot {
        if !isHeld { capture() }
        return frame
    }

    private func capture() {
        ghostty_render_state_update(render, vt)
        var dirty = GHOSTTY_RENDER_STATE_DIRTY_FALSE
        ghostty_render_state_get(render, GHOSTTY_RENDER_STATE_DATA_DIRTY, &dirty)

        var colors = GhosttyRenderStateColors()
        colors.size = MemoryLayout<GhosttyRenderStateColors>.size
        ghostty_render_state_get(render, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors)
        frame.background = RGB(colors.background)
        frame.foreground = RGB(colors.foreground)
        if frame.cols != size.cols || frame.rows != size.rows {
            (frame.cols, frame.rows) = (size.cols, size.rows)
            frame.cells = Array(repeating: blank, count: size.cols * size.rows)
            frame.rowIDs = Array(repeating: RowID(0), count: size.rows)
            dirty = GHOSTTY_RENDER_STATE_DIRTY_FULL
        }

        if dirty != GHOSTTY_RENDER_STATE_DIRTY_FALSE {
            ghostty_render_state_get(render, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &rowIterator)
            var y = 0
            while y < size.rows, ghostty_render_state_row_iterator_next(rowIterator) {
                var changed = dirty == GHOSTTY_RENDER_STATE_DIRTY_FULL
                if !changed { ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_DIRTY, &changed) }
                if changed { captureRow(y) }
                var id = GhosttyRenderStateRowId()
                ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_ID, &id)
                frame.rowIDs[y] = RowID(id.bits.0, id.bits.1)
                y += 1
            }
        }
        ghostty_render_state_clean(render)

        var cur = GhosttyRenderStateCursor()
        cur.size = MemoryLayout<GhosttyRenderStateCursor>.size
        ghostty_render_state_get(render, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cur)
        frame.cursor = nil
        if cur.visible, cur.viewport_has_value {
            let shape: Cursor.Shape = switch cur.visual_style {
            case GHOSTTY_CURSOR_STYLE_BAR: .bar
            case GHOSTTY_CURSOR_STYLE_UNDERLINE: .underline
            case GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW: .hollow
            default: .block
            }
            frame.cursor = Cursor(x: Int(cur.viewport_x) - (cur.wide_tail ? 1 : 0), y: Int(cur.viewport_y), shape: shape,
                                  color: colors.cursor_has_value ? RGB(colors.cursor) : frame.foreground)
        }
        frame.alternateScreen = isAlternateScreen
        var bar = GhosttyTerminalScrollbar()
        ghostty_terminal_get(vt, GHOSTTY_TERMINAL_DATA_SCROLLBAR, &bar)
        (frame.scrollOffset, frame.scrollTotal) = (Int(bar.offset), Int(bar.total))
    }

    private var blank: Cell { Cell(fg: frame.foreground, underlineColor: frame.foreground) }

    private func captureRow(_ y: Int) {
        ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &rowCells)
        var i = y * size.cols
        let end = i + size.cols
        while i < end, ghostty_render_state_row_cells_next(rowCells) {
            defer { i += 1 }
            var cell = blank
            var raw: GhosttyCell = 0
            ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw)
            if raw != 0 { fill(&cell, raw, leftOf: i % size.cols > 0 ? frame.cells[i - 1] : nil) }
            var selected = false
            ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_SELECTED, &selected)
            if selected { cell.flags.insert(.selected) }
            frame.cells[i] = cell
        }
        while i < end {
            frame.cells[i] = blank
            i += 1
        }
    }

    private func fill(_ cell: inout Cell, _ raw: GhosttyCell, leftOf left: Cell?) {
        var rgb = GhosttyColorRgb()
        if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &rgb) == GHOSTTY_SUCCESS {
            cell.fg = RGB(rgb)
        }
        if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &rgb) == GHOSTTY_SUCCESS {
            cell.bg = RGB(rgb)
        }

        var wide = GHOSTTY_CELL_WIDE_NARROW
        ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide)
        if wide == GHOSTTY_CELL_WIDE_WIDE { cell.flags.insert(.wide) }
        if wide == GHOSTTY_CELL_WIDE_SPACER_TAIL, let left {
            cell.flags.insert(.wideTail)
            cell.glyph = left.glyph
        } else {
            var tag = GHOSTTY_CELL_CONTENT_CODEPOINT
            ghostty_cell_get(raw, GHOSTTY_CELL_DATA_CONTENT_TAG, &tag)
            if tag == GHOSTTY_CELL_CONTENT_CODEPOINT {
                ghostty_cell_get(raw, GHOSTTY_CELL_DATA_CODEPOINT, &cell.glyph)
                if cell.glyph == 0x20 { cell.glyph = 0 }
            } else if tag == GHOSTTY_CELL_CONTENT_CODEPOINT_GRAPHEME {
                cell.glyph = clusterID()
            }
        }

        var styled = false
        ghostty_cell_get(raw, GHOSTTY_CELL_DATA_HAS_STYLING, &styled)
        guard styled else {
            cell.underlineColor = cell.fg
            return
        }
        var style = GhosttyStyle()
        ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style)
        func on(_ bit: Int) -> Bool { style.flags & (1 << bit) != 0 }  // GHOSTTY_STYLE_FLAG_*
        if on(0) { cell.flags.insert(.bold) }
        if on(1) { cell.flags.insert(.italic) }
        if on(6) { cell.flags.insert(.strikethrough) }
        if on(7) { cell.flags.insert(.overline) }
        if on(4) { (cell.fg, cell.bg) = (cell.bg ?? frame.background, cell.fg) }
        if on(2) { cell.fg = cell.fg.mixed(with: cell.bg ?? frame.background, 0.45) }
        if on(5) { cell.glyph = 0 }
        cell.underline = Cell.Underline(rawValue: UInt8((style.flags >> 8) & 7)) ?? .single
        cell.underlineColor = switch Int(style.underline_color.tag) {
        case Int(GHOSTTY_STYLE_COLOR_RGB.rawValue): RGB(style.underline_color.value.rgb)
        case Int(GHOSTTY_STYLE_COLOR_PALETTE.rawValue): palette(style.underline_color.value.palette)
        default: cell.fg
        }
    }

    private func palette(_ index: UInt8) -> RGB {
        var all = [GhosttyColorRgb](repeating: GhosttyColorRgb(), count: 256)
        ghostty_terminal_get(vt, GHOSTTY_TERMINAL_DATA_COLOR_PALETTE, &all)
        return RGB(all[Int(index)])
    }

    /// Interns the current cell's grapheme so equal text always has an equal id.
    private func clusterID() -> GlyphID {
        var points = [UInt32](repeating: 0, count: 32)
        let count = points.withUnsafeMutableBufferPointer { p in
            var buf = GhosttyCodepointBuffer(ptr: p.baseAddress, cap: p.count, len: 0)
            ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF, &buf)
            return min(buf.len, p.count)
        }
        var text = ""
        points[..<count].compactMap(Unicode.Scalar.init).forEach { text.unicodeScalars.append($0) }
        if let id = clusterIDs[text] { return id }
        let id = clusterBase + GlyphID(frame.clusters.count)
        frame.clusters.append(text)
        clusterIDs[text] = id
        return id
    }

    // MARK: Modes

    public var isAlternateScreen: Bool {
        var screen = GHOSTTY_TERMINAL_SCREEN_PRIMARY
        ghostty_terminal_get(vt, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen)
        return screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE
    }

    public var isTrackingMouse: Bool {
        var on = false
        ghostty_terminal_get(vt, GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, &on)
        return on
    }

    private func mode(_ value: UInt16) -> Bool {
        var config = GhosttyTerminalModeConfig(mode: ghostty_mode_new(value, false), value: false)
        ghostty_terminal_get(vt, GHOSTTY_TERMINAL_DATA_MODE, &config)
        return config.value
    }

    // MARK: Input encoding

    public func encode(_ input: KeyInput) -> Data {
        ghostty_key_encoder_set_from_terminal(keyEncoder, vt)
        var option = GHOSTTY_OPTION_AS_ALT_LEFT
        ghostty_key_encoder_set(keyEncoder, GHOSTTY_KEY_ENCODER_OPT_MACOS_OPTION_AS_ALT, &option)
        ghostty_key_event_set_action(keyEvent, input.action)
        ghostty_key_event_set_key(keyEvent, input.key)
        ghostty_key_event_set_mods(keyEvent, input.mods)
        ghostty_key_event_set_consumed_mods(keyEvent, input.consumed)
        ghostty_key_event_set_unshifted_codepoint(keyEvent, input.unshifted)
        // The event borrows the text, so encoding has to happen before the buffer goes away.
        return Array(input.text.utf8).withUnsafeBufferPointer { text in
            ghostty_key_event_set_utf8(keyEvent, GhosttyString(ptr: text.baseAddress, len: text.count))
            return encoded { ghostty_key_encoder_encode(keyEncoder, keyEvent, $0, $1, $2) }
        }
    }

    public func encode(mouse action: GhosttyMouseAction, button: GhosttyMouseButton?, at point: GridPoint, mods: GhosttyMods) -> Data {
        ghostty_mouse_encoder_set_from_terminal(mouseEncoder, vt)
        var held = button != nil && action != GHOSTTY_MOUSE_ACTION_RELEASE
        ghostty_mouse_encoder_set(mouseEncoder, GHOSTTY_MOUSE_ENCODER_OPT_ANY_BUTTON_PRESSED, &held)
        ghostty_mouse_event_set_action(mouseEvent, action)
        if let button { ghostty_mouse_event_set_button(mouseEvent, button) } else { ghostty_mouse_event_clear_button(mouseEvent) }
        ghostty_mouse_event_set_mods(mouseEvent, mods)
        ghostty_mouse_event_set_position(mouseEvent, GhosttyMousePosition(x: Float(point.x), y: Float(point.y)))
        return encoded { ghostty_mouse_encoder_encode(mouseEncoder, mouseEvent, $0, $1, $2) }
    }

    /// Whether pasting this would make the program act on it line by line. Programs that ask for brackets
    /// take a paste as one piece of text and leave the decision to the person.
    public func pasteRunsLines(_ text: String) -> Bool { !mode(2004) && text.contains(where: \.isNewline) }

    /// Text as a paste: wrapped if the program asked for brackets, with anything that could break out removed.
    public func encode(paste text: String) -> Data {
        var bytes = Array(text.utf8CString.dropLast())
        let bracketed = mode(2004)
        return encoded(capacity: bytes.count + 64) { ghostty_paste_encode(&bytes, bytes.count, bracketed, $0, $1, $2) }
    }

    public func encode(focused: Bool) -> Data {
        guard mode(1004) else { return Data() }
        return encoded { ghostty_focus_encode(focused ? GHOSTTY_FOCUS_GAINED : GHOSTTY_FOCUS_LOST, $0, $1, $2) }
    }

    private func encoded(capacity: Int = 256, _ body: (UnsafeMutablePointer<UInt8>?, Int, UnsafeMutablePointer<Int>) -> GhosttyResult) -> Data {
        var out = [UInt8](repeating: 0, count: capacity)
        var count = 0
        var result = body(&out, out.count, &count)
        if result == GHOSTTY_OUT_OF_SPACE {
            out = [UInt8](repeating: 0, count: count)
            result = body(&out, out.count, &count)
        }
        return result == GHOSTTY_SUCCESS ? Data(out[..<count]) : Data()
    }

    // MARK: Scrolling

    /// Scrolls by whole lines, up when negative. Returns bytes for programs that take the wheel themselves.
    public func scroll(lines: Int, at point: GridPoint, mods: GhosttyMods) -> Data {
        guard lines != 0 else { return Data() }
        if isTrackingMouse {
            let one = encode(mouse: GHOSTTY_MOUSE_ACTION_PRESS, button: lines < 0 ? GHOSTTY_MOUSE_BUTTON_FOUR : GHOSTTY_MOUSE_BUTTON_FIVE,
                             at: point, mods: mods)
            return (0..<abs(lines)).reduce(into: Data()) { all, _ in all += one }
        }
        if isAlternateScreen {
            guard mode(1007) else { return Data() }
            let arrow = encode(KeyInput(key: lines < 0 ? GHOSTTY_KEY_ARROW_UP : GHOSTTY_KEY_ARROW_DOWN,
                                        action: GHOSTTY_KEY_ACTION_PRESS, mods: 0))
            return (0..<abs(lines)).reduce(into: Data()) { all, _ in all += arrow }
        }
        var to = GhosttyTerminalScrollViewport()
        to.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA
        to.value.delta = lines
        ghostty_terminal_scroll_viewport(vt, to)
        return Data()
    }

    public func scrollToBottom() {
        var to = GhosttyTerminalScrollViewport()
        to.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM
        ghostty_terminal_scroll_viewport(vt, to)
    }

    // MARK: Selection

    public func mouseDown(at point: GridPoint, time: UInt64, repeatInterval: UInt64) {
        guard var ref = ref(at: point) else { return }
        var pos = GhosttySurfacePosition(x: point.x, y: point.y)
        var (time, interval, distance) = (time, repeatInterval, Double(size.cellWidth))
        ghostty_selection_gesture_event_set(press, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &ref)
        ghostty_selection_gesture_event_set(press, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, &pos)
        ghostty_selection_gesture_event_set(press, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_TIME_NS, &time)
        ghostty_selection_gesture_event_set(press, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REPEAT_INTERVAL_NS, &interval)
        ghostty_selection_gesture_event_set(press, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REPEAT_DISTANCE, &distance)
        select(with: press)
    }

    public func mouseDragged(to point: GridPoint, rectangle: Bool) {
        guard var ref = ref(at: point) else { return }
        ghostty_selection_gesture_event_set(drag, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &ref)
        position(drag, point, rectangle)
        select(with: drag)
    }

    /// Call repeatedly while a drag is held past an edge. Returns false once there is nothing to scroll.
    public func autoscroll(at point: GridPoint, rectangle: Bool) -> Bool {
        var direction = GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE
        ghostty_selection_gesture_get(gesture, vt, GHOSTTY_SELECTION_GESTURE_DATA_AUTOSCROLL, &direction)
        guard direction != GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE else { return false }
        var at = coordinate(point)
        ghostty_selection_gesture_event_set(tick, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_VIEWPORT, &at)
        position(tick, point, rectangle)
        select(with: tick)
        return true
    }

    public func mouseUp() {
        ghostty_selection_gesture_event(gesture, vt, release, nil)
    }

    public func selectAll() {
        var all = GhosttySelection()
        if ghostty_terminal_select_all(vt, &all) == GHOSTTY_SUCCESS { set(GHOSTTY_TERMINAL_OPT_SELECTION, all) }
    }

    public func clearSelection() {
        ghostty_terminal_set(vt, GHOSTTY_TERMINAL_OPT_SELECTION, nil)
    }

    public var selectedText: String? {
        var selection = GhosttySelection()
        guard ghostty_terminal_get(vt, GHOSTTY_TERMINAL_DATA_SELECTION, &selection) == GHOSTTY_SUCCESS else { return nil }
        return text(in: selection)
    }

    private func position(_ event: GhosttySelectionGestureEvent, _ point: GridPoint, _ rectangle: Bool) {
        var pos = GhosttySurfacePosition(x: point.x, y: point.y)
        var rect = rectangle
        var geometry = GhosttySelectionGestureGeometry(columns: UInt32(size.cols), cell_width: UInt32(size.cellWidth), padding_left: 0,
                                                       screen_height: UInt32(size.rows * size.cellHeight))
        ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, &pos)
        ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_RECTANGLE, &rect)
        ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_GEOMETRY, &geometry)
    }

    private func select(with event: GhosttySelectionGestureEvent) {
        var selection = GhosttySelection()
        if ghostty_selection_gesture_event(gesture, vt, event, &selection) == GHOSTTY_SUCCESS {
            set(GHOSTTY_TERMINAL_OPT_SELECTION, selection)
        } else {
            clearSelection()
        }
    }

    private func text(in selection: GhosttySelection) -> String? {
        var formatter: GhosttyFormatter?
        guard ghostty_formatter_terminal_new(nil, &formatter, vt) == GHOSTTY_SUCCESS else { return nil }
        defer { ghostty_formatter_free(formatter) }
        var (emit, yes, selection) = (GHOSTTY_FORMATTER_FORMAT_PLAIN, true, selection)
        ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EMIT, &emit)
        ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &yes)
        ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_TRIM, &yes)
        ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection)
        var buf: UnsafeMutablePointer<UInt8>?
        var len = 0
        guard ghostty_formatter_format_alloc(formatter, nil, &buf, &len) == GHOSTTY_SUCCESS else { return nil }
        defer { ghostty_free(nil, buf, len) }
        return String(decoding: UnsafeBufferPointer(start: buf, count: len), as: UTF8.self)
    }

    private func coordinate(_ p: GridPoint) -> GhosttyPointCoordinate {
        GhosttyPointCoordinate(x: UInt16(min(max(0, Int(p.x) / size.cellWidth), size.cols - 1)),
                               y: UInt32(min(max(0, Int(p.y) / size.cellHeight), size.rows - 1)))
    }

    private func ref(at p: GridPoint) -> GhosttyGridRef? {
        var point = GhosttyPoint()
        point.tag = GHOSTTY_POINT_TAG_VIEWPORT
        point.value.coordinate = coordinate(p)
        var ref = GhosttyGridRef()
        return ghostty_terminal_grid_ref(vt, point, &ref) == GHOSTTY_SUCCESS ? ref : nil
    }

    // MARK: Search

    public struct SearchResult: Equatable, Sendable {
        /// 1 is the newest match; 0 when nothing matches.
        public var index, count: Int
    }

    /// Selects the next match, from the newest text towards older, and scrolls it into view. Wraps around.
    public func search(_ text: String, backwards: Bool) -> SearchResult {
        if search == nil { ghostty_search_new(nil, &search, vt) }
        Array(text.utf8).withUnsafeBufferPointer {
            var needle = GhosttyString(ptr: $0.baseAddress, len: $0.count)
            ghostty_search_set(search, GHOSTTY_SEARCH_OPT_NEEDLE, &needle)
        }
        ghostty_search_run(search)
        var result = SearchResult(index: 0, count: 0)
        ghostty_search_get(search, GHOSTTY_SEARCH_DATA_TOTAL_MATCHES, &result.count)
        var match = GhosttySelection()
        guard result.count > 0, (backwards ? ghostty_search_select_prev(search) : ghostty_search_select_next(search)) == GHOSTTY_SUCCESS,
              ghostty_search_get(search, GHOSTTY_SEARCH_DATA_SELECTED_INDEX, &result.index) == GHOSTTY_SUCCESS,
              ghostty_search_get(search, GHOSTTY_SEARCH_DATA_SELECTED_MATCH, &match) == GHOSTTY_SUCCESS else {
            clearSelection()
            return SearchResult(index: 0, count: 0)
        }
        result.index += 1
        set(GHOSTTY_TERMINAL_OPT_SELECTION, match)
        return result
    }

    public func endSearch() {
        ghostty_search_free(search)
        search = nil
    }

    // MARK: Links

    /// The web or mail link under a point: one the program marked, or an address written out in the text.
    public func link(at point: GridPoint) -> URL? {
        guard var ref = ref(at: point) else { return nil }
        let marked = encoded(capacity: 2048) { ghostty_grid_ref_hyperlink_uri(&ref, $0, $1, $2) }
        var found = String(decoding: marked, as: UTF8.self)
        if found.isEmpty {
            let boundaries = " \t\"'`<>|│".unicodeScalars.map(\.value)
            var word = GhosttySelection()
            let ok = boundaries.withUnsafeBufferPointer { b in
                var options = GhosttyTerminalSelectWordOptions()
                options.size = MemoryLayout<GhosttyTerminalSelectWordOptions>.size
                options.ref = ref
                options.boundary_codepoints = b.baseAddress
                options.boundary_codepoints_len = b.count
                return ghostty_terminal_select_word(vt, &options, &word) == GHOSTTY_SUCCESS
            }
            guard ok, let text = text(in: word), let match = text.firstMatch(of: #/(https?://|mailto:)\S+/#) else { return nil }
            found = String(match.0)
            while let last = found.last, ".,;:!?".contains(last) || (last == ")" && !found.contains("(")) || (last == "]" && !found.contains("[")) {
                found.removeLast()
            }
        }
        guard let url = URL(string: found), ["http", "https", "mailto"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }

    // MARK: Callbacks

    private func set<T>(_ option: GhosttyTerminalOption, _ value: T) {
        withUnsafePointer(to: value) { _ = ghostty_terminal_set(vt, option, $0) }
    }

    private func installCallbacks() {
        func callback<F>(_ option: GhosttyTerminalOption, _ function: F) {
            ghostty_terminal_set(vt, option, unsafeBitCast(function, to: UnsafeRawPointer.self))
        }
        ghostty_terminal_set(vt, GHOSTTY_TERMINAL_OPT_USERDATA, Unmanaged.passUnretained(self).toOpaque())

        let reply: GhosttyTerminalWritePtyFn = { _, me, data, len in
            if let data { Terminal.from(me).onReply(Data(bytes: data, count: len)) }
        }
        callback(GHOSTTY_TERMINAL_OPT_WRITE_PTY, reply)

        let bell: GhosttyTerminalBellFn = { _, me in Terminal.from(me).onEvent(.bell) }
        callback(GHOSTTY_TERMINAL_OPT_BELL, bell)

        let title: GhosttyTerminalTitleChangedFn = { vt, me in
            var s = GhosttyString()
            ghostty_terminal_get(vt, GHOSTTY_TERMINAL_DATA_TITLE, &s)
            Terminal.from(me).onEvent(.title(String(decoding: UnsafeBufferPointer(start: s.ptr, count: s.len), as: UTF8.self)))
        }
        callback(GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, title)

        let hold: GhosttyTerminalRenderHoldFn = { _, me, held in
            let t = Terminal.from(me)
            // The screen holds exactly the finished frame at this instant, so keep it before it is overwritten.
            if held {
                t.capture()
                t.holdCount += 1
            }
            t.isHeld = held
        }
        callback(GHOSTTY_TERMINAL_OPT_RENDER_HOLD, hold)

        let prompt: GhosttyTerminalSemanticPromptFn = { _, me, event in
            guard let event, event.pointee.kind == GHOSTTY_SEMANTIC_PROMPT_COMMAND_END else { return }
            Terminal.from(me).onEvent(.commandEnded(status: event.pointee.has_exit_code ? event.pointee.exit_code : nil))
        }
        callback(GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT, prompt)

        let unknown: GhosttyTerminalUnknownSequenceFn = { _, me, sequence in
            guard let sequence, sequence.pointee.tag == GHOSTTY_TERMINAL_UNKNOWN_SEQUENCE_OSC, !sequence.pointee.value.osc.truncated else { return }
            let content = sequence.pointee.value.osc.content
            let text = String(decoding: UnsafeBufferPointer(start: content.ptr, count: content.len), as: UTF8.self)
            if let message = AgentMessage(osc: text) { Terminal.from(me).onEvent(.agent(message)) }
        }
        callback(GHOSTTY_TERMINAL_OPT_UNKNOWN_SEQUENCE, unknown)
        set(GHOSTTY_TERMINAL_OPT_UNKNOWN_MAX_BYTES, 2048)

        let size: GhosttyTerminalSizeFn = { _, me, out in
            let s = Terminal.from(me).size
            out?.pointee = GhosttySizeReportSize(rows: UInt16(s.rows), columns: UInt16(s.cols),
                                                 cell_width: UInt32(s.cellWidth), cell_height: UInt32(s.cellHeight))
            return true
        }
        callback(GHOSTTY_TERMINAL_OPT_SIZE, size)

        let scheme: GhosttyTerminalColorSchemeFn = { _, _, out in
            out?.pointee = GHOSTTY_COLOR_SCHEME_DARK
            return true
        }
        callback(GHOSTTY_TERMINAL_OPT_COLOR_SCHEME, scheme)

        let attributes: GhosttyTerminalDeviceAttributesFn = { _, _, out in
            guard let out else { return false }
            var a = GhosttyDeviceAttributes()
            a.primary.conformance_level = 62  // VT220
            a.primary.features.0 = 22  // ANSI colour
            a.primary.features.1 = 52  // clipboard writes
            a.primary.num_features = 2
            a.secondary.device_type = 1
            out.pointee = a
            return true
        }
        callback(GHOSTTY_TERMINAL_OPT_DEVICE_ATTRIBUTES, attributes)

        // Programs may put text on the clipboard but never read it: reading is left unanswered on purpose.
        let copy: GhosttyTerminalClipboardWriteFn = { _, me, write in
            guard let write else { return }
            var answer = GhosttyClipboardWriteReply()
            answer.size = MemoryLayout<GhosttyClipboardWriteReply>.size
            answer.result = GHOSTTY_CLIPBOARD_WRITE_RESULT_UNSUPPORTED
            for item in UnsafeBufferPointer(start: write.pointee.contents, count: write.pointee.contents_len) {
                let mime = String(decoding: UnsafeBufferPointer(start: item.mime.ptr, count: item.mime.len), as: UTF8.self)
                guard mime.hasPrefix("text/plain") else { continue }
                let text = String(decoding: UnsafeBufferPointer(start: item.data.ptr, count: item.data.len), as: UTF8.self)
                Terminal.from(me).onEvent(.copy(text))
                answer.result = GHOSTTY_CLIPBOARD_WRITE_RESULT_SUCCESS
            }
            write.pointee.reply(write, &answer)
        }
        callback(GHOSTTY_TERMINAL_OPT_CLIPBOARD_WRITE, copy)
    }

    private static func from(_ userdata: UnsafeMutableRawPointer?) -> Terminal {
        Unmanaged<Terminal>.fromOpaque(userdata!).takeUnretainedValue()
    }
}
