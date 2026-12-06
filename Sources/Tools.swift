import AppKit
import ApplicationServices
import ScreenCaptureKit

// MARK: - Screen pictures

enum ScreenCapture {
    struct Target {
        let displayID: CGDirectDisplayID?
        let scale: CGFloat
    }

    struct Shot {
        let jpeg: Data
        let thumbnail: NSImage
    }

    enum Failure: LocalizedError {
        case noDisplay
        case encoding
        var errorDescription: String? {
            switch self {
            case .noDisplay: return L("Kein Bildschirm gefunden.", "No screen found.")
            case .encoding: return L("Das Bild konnte nicht verarbeitet werden.", "Couldn't process the picture.")
            }
        }
    }

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the macOS permission prompt (only the first time; afterwards it does nothing).
    static func requestPermission() { CGRequestScreenCaptureAccess() }

    /// The screen under the mouse pointer. Call on the main thread.
    static func currentTarget() -> Target {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let id = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        return Target(displayID: id, scale: screen?.backingScaleFactor ?? 2)
    }

    /// The whole screen, without this app's own windows. Used for live sharing.
    static func capture(_ target: Target, maxLongEdge: CGFloat = 2000) async throws -> Shot {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == target.displayID }) ?? content.displays.first
        else { throw Failure.noDisplay }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])

        let pixelWidth = CGFloat(display.width) * target.scale
        let pixelHeight = CGFloat(display.height) * target.scale
        let factor = min(1, maxLongEdge / max(pixelWidth, pixelHeight))
        let config = SCStreamConfiguration()
        config.width = Int(pixelWidth * factor)
        config.height = Int(pixelHeight * factor)
        config.showsCursor = true

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let jpeg = jpegData(image) else { throw Failure.encoding }
        return Shot(jpeg: jpeg, thumbnail: thumbnail(of: image))
    }

    /// Lets the user drag a rectangle with the system's own crosshair (Esc cancels).
    /// Calls back on the main thread with the picture, or nil when cancelled.
    static func captureRegion(completion: @escaping (Shot?) -> Void) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("jarvis-\(UUID().uuidString).jpg")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-i", "-x", "-t", "jpg", url.path]
        task.terminationHandler = { _ in
            let shot = shot(fromFile: url)
            try? FileManager.default.removeItem(at: url)
            DispatchQueue.main.async { completion(shot) }
        }
        do {
            try task.run()
        } catch {
            completion(nil)
        }
    }

    private static func shot(fromFile url: URL, maxLongEdge: CGFloat = 2000) -> Shot? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            var image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let longEdge = CGFloat(max(image.width, image.height))
        if longEdge > maxLongEdge, let smaller = scaled(image, factor: maxLongEdge / longEdge) {
            image = smaller
        }
        guard let jpeg = jpegData(image) else { return nil }
        return Shot(jpeg: jpeg, thumbnail: thumbnail(of: image))
    }

    private static func jpegData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.82])
    }

    private static func scaled(_ image: CGImage, factor: CGFloat) -> CGImage? {
        let width = max(1, Int(CGFloat(image.width) * factor))
        let height = max(1, Int(CGFloat(image.height) * factor))
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func thumbnail(of image: CGImage) -> NSImage {
        let factor = min(1, 360 / CGFloat(max(1, image.width)))
        let small = scaled(image, factor: factor) ?? image
        return NSImage(cgImage: small, size: NSSize(width: small.width / 2, height: small.height / 2))
    }
}

// MARK: - Marked text

/// While running, reports text the user marks in other apps.
/// With the Accessibility permission it reads the selection directly; without it,
/// it still picks up everything the user copies with ⌘C.
final class SelectionWatcher {
    var onText: ((String) -> Void)?
    private var timer: Timer?
    private var lastChangeCount = 0
    private var lastSelection = ""
    private var preparedPIDs = Set<pid_t>()

    var isTrusted: Bool { AXIsProcessTrusted() }

    func start() {
        stop()
        lastChangeCount = NSPasteboard.general.changeCount
        lastSelection = ""
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let pasteboard = NSPasteboard.general
        if pasteboard.changeCount != lastChangeCount {
            lastChangeCount = pasteboard.changeCount
            // Skip what password managers mark as secret or temporary (nspasteboard.org convention).
            let secret = pasteboard.types?.contains {
                $0.rawValue == "org.nspasteboard.ConcealedType" || $0.rawValue == "org.nspasteboard.TransientType"
            } ?? false
            if pasteboard.changeCount != Clipboard.ownChangeCount, !secret,
                let copied = pasteboard.string(forType: .string), emit(copied)
            {
                return
            }
        }

        // Read the live selection only once the mouse is released, so a drag reports once.
        guard AXIsProcessTrusted(), NSEvent.pressedMouseButtons == 0,
            let app = NSWorkspace.shared.frontmostApplication,
            app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return }
        let selection = selectedText(pid: app.processIdentifier) ?? ""
        guard selection != lastSelection else { return }
        lastSelection = selection
        _ = emit(selection)
    }

    @discardableResult
    private func emit(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else { return false }
        onText?(text)
        return true
    }

    private func selectedText(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        if !preparedPIDs.contains(pid) {
            preparedPIDs.insert(pid)
            // Chrome- and Electron-based apps only expose their text once asked to.
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
            let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID()
        else { return nil }
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element as! AXUIElement, kAXSelectedTextAttribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }
}
