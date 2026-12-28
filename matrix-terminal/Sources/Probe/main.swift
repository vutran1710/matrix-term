// Developer probe: runs the real app and feeds its window real key events from a script on stdin, so
// input, drawing and latency can be checked without screen-recording or accessibility rights.
// Commands: record FILE | stop | type TEXT | slow TEXT | key CODE [shift,ctrl,alt,cmd] | wait SECONDS | shot FILE
//           screen INDEX | size W H | paste TEXT | click X Y | drag X0 Y0 X1 Y1 | wheel LINES | source INPUT_SOURCE_ID | compose TEXT | commit TEXT | menu ITEM | state | hide | show | quit | early
import AppKit
import AVFoundation
import MatrixUI

typealias WindowImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
let windowImage = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), to: WindowImage.self)

@MainActor func press(_ code: UInt16, _ text: String, _ mods: NSEvent.ModifierFlags = []) {
    guard let window = NSApp.windows.first(where: { $0.contentView is any NSTextInputClient }) else { return }
    for type in [NSEvent.EventType.keyDown, .keyUp] {
        let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                 windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                                 isARepeat: false, keyCode: code)!
        NSApp.sendEvent(e)
    }
}

let codes: [Character: UInt16] = Dictionary(uniqueKeysWithValues: zip(
    "abcdefghijklmnopqrstuvwxyz0123456789 -=[]\\;',./`\r\t",
    [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6, 29, 18, 19, 20, 21, 23, 22, 26, 28, 25,
     49, 27, 24, 33, 30, 42, 41, 39, 43, 47, 44, 50, 36, 48]))
let shifted: [Character: Character] = Dictionary(uniqueKeysWithValues: zip("!@#$%^&*()_+{}|:\"<>?~", "1234567890-=[]\\;',./`"))

@MainActor func type(_ text: String, every pause: Double) async throws {
    for c in text.replacingOccurrences(of: "\\n", with: "\r") {
        let base = shifted[c] ?? Character(c.lowercased())
        press(codes[base] ?? 0, String(c), shifted[c] != nil || c.isUppercase ? .shift : [])
        try await Task.sleep(for: .seconds(pause))
    }
}

/// Films the window from its own pictures, in real time at 60 frames a second. One picture takes longer than
/// a frame, so several threads take turns and the frames are put back in order before they are written.
final class Recorder: @unchecked Sendable {
    private let writer: AVAssetWriter, input: AVAssetWriterInput, pixels: AVAssetWriterInputPixelBufferAdaptor
    private let clock = DispatchQueue(label: "recorder.clock", qos: .userInteractive), order = DispatchQueue(label: "recorder.order", qos: .userInitiated)
    private let workers = DispatchQueue(label: "recorder.workers", qos: .userInitiated, attributes: .concurrent), slots = DispatchSemaphore(value: 6)
    private let timer: DispatchSourceTimer, start = CACurrentMediaTime(), width: Int, height: Int
    private var next = 0  // clock only
    private var waiting: [Int: (CVPixelBuffer?, Double)] = [:], written = 0, frames = 0  // order only

    init?(_ path: String, window: UInt32) throws {
        guard let first = windowImage(.null, 8, window, 1)?.takeRetainedValue() else { return nil }
        (width, height) = (first.width / 2 * 2, first.height / 2 * 2)
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(url: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 50_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
        ])
        input.expectsMediaDataInRealTime = true
        pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        timer = DispatchSource.makeTimerSource(flags: .strict, queue: clock)
        timer.schedule(deadline: .now(), repeating: 1 / 60, leeway: .nanoseconds(0))
        timer.setEventHandler { [unowned self] in
            guard slots.wait(timeout: .now()) == .success else { return }  // all busy: this frame is dropped
            let number = next
            next += 1
            workers.async { [self] in
                let at = CACurrentMediaTime() - start, buffer = picture(of: window)
                slots.signal()
                order.async { [self] in
                    waiting[number] = (buffer, at)
                    while let (buffer, at) = waiting.removeValue(forKey: written) {
                        written += 1
                        if let buffer, input.isReadyForMoreMediaData, pixels.append(buffer, withPresentationTime: CMTime(seconds: at, preferredTimescale: 6000)) { frames += 1 }
                    }
                }
            }
        }
        timer.resume()
    }

    private func picture(of window: UInt32) -> CVPixelBuffer? {
        guard let image = windowImage(.null, 8, window, 1)?.takeRetainedValue(), let pool = pixels.pixelBufferPool else { return nil }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let g = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                          bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        g.interpolationQuality = .none
        g.setBlendMode(.copy)
        g.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    func finish() async {
        clock.sync { timer.cancel() }
        workers.sync(flags: .barrier) {}
        order.sync {}
        input.markAsFinished()
        await writer.finishWriting()
        let seconds = CACurrentMediaTime() - start
        print("recorded \(frames) frames of \(next), \(width)x\(height), \(String(format: "%.1f", Double(frames) / seconds)) fps")
    }
}
@MainActor var recorder: Recorder?

@MainActor func run(_ line: String) async throws {
    let parts = line.split(separator: " ", maxSplits: 1).map(String.init), rest = parts.count > 1 ? parts[1] : ""
    let words = rest.split(separator: " ").map(String.init), numbers = words.compactMap(Double.init)
    guard let window = NSApp.windows.first(where: { $0.contentView is any NSTextInputClient }), let view = window.contentView else { return }
    func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double) {
        // Queued, not sent: buttons and sliders wait for the release in the queue.
        NSApp.postEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: view.bounds.height - y), modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
    }
    switch parts.first {
    case "type": try await type(rest, every: 0.004)
    case "slow": try await type(rest, every: 0.055)
    case "key":
        var mods: NSEvent.ModifierFlags = []
        for (name, flag) in [("shift", NSEvent.ModifierFlags.shift), ("ctrl", .control), ("alt", .option), ("cmd", .command)]
            where words.count > 1 && words[1].contains(name) { mods.insert(flag) }
        let code = UInt16(numbers[0])
        press(code, words.count > 2 ? words[2] : [123: "\u{F702}", 124: "\u{F703}", 125: "\u{F701}", 126: "\u{F700}", 51: "\u{7F}", 53: "\u{1B}", 36: "\r"][code] ?? "", mods)
    case "wait": try await Task.sleep(for: .seconds(numbers[0]))
    case "shot":
        guard let image = windowImage(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue() else { return print("no image") }
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: rest))
    case "size": window.setContentSize(NSSize(width: numbers[0], height: numbers[1]))
    case "paste":
        let board = NSPasteboard.general, before = board.string(forType: .string)
        board.clearContents()
        board.setString(rest.replacingOccurrences(of: "\\n", with: "\n"), forType: .string)
        NSApp.sendAction(#selector(NSText.paste(_:)), to: view, from: nil)
        board.clearContents()
        if let before { board.setString(before, forType: .string) }
    case "screen":  // its index in the system's list
        let area = NSScreen.screens[Int(numbers[0])].visibleFrame
        window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2, y: area.midY - window.frame.height / 2))
    case "click":
        mouse(.leftMouseDown, numbers[0], numbers[1])
        mouse(.leftMouseUp, numbers[0], numbers[1])
    case "record":
        // A window that is covered or on another desktop stops drawing.
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.orderFrontRegardless()
        try await Task.sleep(for: .seconds(0.3))
        recorder = try Recorder(rest, window: UInt32(window.windowNumber))
    case "stop":
        await recorder?.finish()
        recorder = nil
    case "drag":
        mouse(.leftMouseDown, numbers[0], numbers[1])
        for step in 1...10 {
            try await Task.sleep(for: .seconds(0.02))
            let part = Double(step) / 10
            mouse(.leftMouseDragged, numbers[0] + (numbers[2] - numbers[0]) * part, numbers[1] + (numbers[3] - numbers[1]) * part)
        }
        mouse(.leftMouseUp, numbers[2], numbers[3])
    case "wheel":
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(numbers[0]), wheel2: 0, wheel3: 0)!
        view.scrollWheel(with: NSEvent(cgEvent: e)!)
    case "compose": (view as? any NSTextInputClient)?.setMarkedText(rest, selectedRange: NSRange(), replacementRange: NSRange())
    case "commit": (view as? any NSTextInputClient)?.insertText(rest, replacementRange: NSRange())
    case "source":
        view.inputContext?.selectedKeyboardInputSource = rest.isEmpty ? nil : rest
        print("source", view.inputContext?.selectedKeyboardInputSource ?? "nil")
    case "menu":
        for item in NSApp.mainMenu!.items { if let i = item.submenu?.item(withTitle: rest) { NSApp.sendAction(i.action!, to: view.responds(to: i.action!) ? view : NSApp.delegate, from: i) } }
    case "state": FileHandle.standardError.write(Data("visible \(window.occlusionState.contains(.visible)), ordered in \(window.isVisible), this desktop \(window.isOnActiveSpace), app hidden \(NSApp.isHidden), at \(window.frame)\n".utf8))
    case "hide": NSApp.hide(nil)
    case "show": NSApp.activate()
    case "quit": quit()
    default: print("unknown:", line)
    }
}

/// From a timer, as a menu click would: quitting inside a task would block the main queue it waits on.
@MainActor func quit() {
    Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { _ in MainActor.assumeIsolated { NSApp.terminate(nil) } }
    // Agrees if the app asks about programs still running.
    Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { _ in MainActor.assumeIsolated { press(36, "\r") } }
}

let script = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
Task { @MainActor in
    NSApp.deactivate()
    // "early" as the first line catches the opening too.
    try await Task.sleep(for: .seconds(script.first == "early" ? 0.1 : 1.5))
    for line in script where line != "early" { try await run(line) }
    quit()
}
MainActor.assumeIsolated { runApp() }
