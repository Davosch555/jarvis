import AppKit
import Carbon.HIToolbox
import Combine
import ServiceManagement
import SwiftUI

// MARK: - Global hotkey (Carbon, needs no accessibility permission)

final class HotKey {
    private var ref: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let callback: () -> Void
    private(set) var registered = false

    init(keyCode: UInt32, modifiers: UInt32, callback: @escaping () -> Void) {
        self.callback = callback
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData in
                guard let userData else { return noErr }
                let hotKey = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async { hotKey.callback() }
                return noErr
            }, 1, &spec, me, &handlerRef)
        let id = EventHotKeyID(signature: OSType(0x4A52_5631), id: 1)
        let status = RegisterEventHotKey(
            keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
        registered = (status == noErr)
    }
}

// MARK: - Chat window

final class PanelController: NSObject, NSWindowDelegate {
    let panel: GlassPanel
    let state: ChatState
    private(set) var modelBox: GlassPanel?
    private var modelBoxMonitors: [Any] = []
    private var bag = Set<AnyCancellable>()
    private let defaults = UserDefaults.standard
    private static let defaultWidth: CGFloat = 600
    private static let defaultChatHeight: CGFloat = 480
    private var width = PanelController.defaultWidth
    private var chatHeight = PanelController.defaultChatHeight
    private var expanded = false
    private var positioned = false
    private var programmaticResize = false

    init(state: ChatState) {
        self.state = state
        panel = GlassWindow.make(
            size: NSSize(width: width, height: state.compactHeight), radius: kWindowRadius,
            allowsKey: true, resizable: true, movable: true, root: RootView(state: state))
        super.init()
        panel.delegate = self

        if defaults.object(forKey: "originX") != nil {
            panel.setFrameOrigin(
                NSPoint(x: defaults.double(forKey: "originX"), y: defaults.double(forKey: "originY")))
            positioned = true
        }

        state.requestShow = { [weak self] focus in self?.show(focus: focus) }
        state.requestHide = { [weak self] in self?.hide() }

        state.$messages
            .map { !$0.isEmpty }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] isExpanded in
                guard let self else { return }
                self.expanded = isExpanded
                self.applyMode(animated: true)
            }
            .store(in: &bag)

        state.$compactHeight
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyMode(animated: false) }
            .store(in: &bag)

        state.$showModelBox
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] visible in self?.setModelBox(visible) }
            .store(in: &bag)

        // Step aside while the user drags out a screenshot area.
        state.$isCapturingRegion
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] capturing in self?.panel.alphaValue = capturing ? 0 : 1 }
            .store(in: &bag)
    }

    // The bar stays where it is; the conversation grows upward out of it.
    private func applyMode(animated: Bool) {
        var frame = panel.frame
        let compact = max(60, state.compactHeight)
        frame.size.width = width
        frame.size.height = expanded ? max(chatHeight, compact + 70) : compact

        if expanded {
            panel.contentMinSize = NSSize(width: 320, height: compact + 70)
            panel.contentMaxSize = NSSize(width: 4000, height: 4000)
        } else {
            panel.contentMinSize = NSSize(width: 320, height: compact)
            panel.contentMaxSize = NSSize(width: 4000, height: compact)
        }

        if let visible = screen(for: frame)?.visibleFrame {
            let margin: CGFloat = 8
            if frame.height > visible.height - 2 * margin { frame.size.height = visible.height - 2 * margin }
            if frame.maxY > visible.maxY - margin { frame.origin.y = visible.maxY - margin - frame.height }
            if frame.minY < visible.minY + margin { frame.origin.y = visible.minY + margin }
        }

        guard frame != panel.frame else { return }
        state.showModelBox = false
        if animated && panel.isVisible {
            programmaticResize = true
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.26
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            } completionHandler: { [weak self] in
                self?.programmaticResize = false
                self?.panel.invalidateShadow()
            }
        } else {
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
        }
    }

    private func screen(for frame: NSRect) -> NSScreen? {
        let center = NSPoint(x: frame.midX, y: frame.midY)
        return NSScreen.screens.first { NSPointInRect(center, $0.frame) } ?? panel.screen ?? NSScreen.main
    }

    static func mouseScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    private func place(on screen: NSScreen) {
        let visible = screen.visibleFrame
        var frame = panel.frame
        frame.origin.x = (visible.midX - frame.width / 2).rounded()
        frame.origin.y = (visible.minY + visible.height * 0.30).rounded()
        panel.setFrame(frame, display: false)
        positioned = true
    }

    func toggle() {
        if panel.isVisible && panel.isKeyWindow { hide() } else { show(focus: true) }
    }

    /// Brings the window up. Without `focus` it appears but leaves the keyboard where it is.
    func show(focus: Bool) {
        if !panel.isVisible {
            // Every time it opens, it opens in its standard size.
            width = Self.defaultWidth
            chatHeight = Self.defaultChatHeight
            if let screen = Self.mouseScreen() {
                let overlap = screen.visibleFrame.intersection(panel.frame)
                let mostlyOnScreen = overlap.width * overlap.height > panel.frame.width * panel.frame.height * 0.6
                if !positioned || !mostlyOnScreen { place(on: screen) }
            }
            applyMode(animated: false)
            panel.alphaValue = 0
            if focus { panel.makeKeyAndOrderFront(nil) }
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                panel.animator().alphaValue = 1
            }
        } else if focus {
            panel.makeKeyAndOrderFront(nil)
        }
        guard focus else { return }
        state.focusTick += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            self?.state.focusTick += 1
        }
    }

    func hide() {
        state.showModelBox = false
        guard panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.1
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            self?.panel.orderOut(nil)
            self?.panel.alphaValue = 1
        }
    }

    // MARK: Model box

    private func setModelBox(_ visible: Bool) {
        if !visible {
            modelBoxMonitors.forEach { NSEvent.removeMonitor($0) }
            modelBoxMonitors = []
            if let box = modelBox {
                panel.removeChildWindow(box)
                box.orderOut(nil)
            }
            modelBox = nil
            return
        }
        guard modelBox == nil, panel.isVisible else {
            if !panel.isVisible { state.showModelBox = false }
            return
        }

        let size = ModelBoxView.size
        let box = GlassWindow.make(
            size: size, radius: 26, allowsKey: false, resizable: false, movable: false,
            root: ModelBoxView(state: state))

        // Right-aligned with the input, floating just above it.
        let frame = panel.frame
        var origin = NSPoint(
            x: frame.maxX - kOuterPad - size.width,
            y: expanded ? frame.minY + state.compactHeight - kOuterPad + 8 : frame.maxY + 8)
        if let visibleFrame = screen(for: frame)?.visibleFrame {
            origin.y = min(origin.y, visibleFrame.maxY - size.height - 4)
            origin.x = max(visibleFrame.minX + 4, origin.x)
        }
        box.setFrameOrigin(NSPoint(x: origin.x, y: origin.y - 6))
        box.alphaValue = 0
        panel.addChildWindow(box, ordered: .above)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            box.animator().alphaValue = 1
            box.animator().setFrameOrigin(origin)
        }
        modelBox = box

        // Any click outside the box closes it.
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self, weak box] event in
            if event.window !== box {
                self?.state.modelBoxClosedAt = Date()
                self?.state.showModelBox = false
            }
            return event
        }) {
            modelBoxMonitors.append(local)
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            self?.state.showModelBox = false
        }) {
            modelBoxMonitors.append(global)
        }
    }

    // MARK: NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        // Like Spotlight while it is just the empty bar; with a conversation or context it stays on top.
        if state.messages.isEmpty && state.attachments.isEmpty && state.hint == nil { hide() }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        // Only remember sizes the user dragged, not our own grow/shrink animation.
        guard !programmaticResize else { return }
        // (Kept only while the window stays open.)
        width = panel.frame.width
        if expanded { chatHeight = panel.frame.height }
        panel.invalidateShadow()
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        state.showModelBox = false
    }

    func windowDidResize(_ notification: Notification) {
        if panel.inLiveResize { panel.invalidateShadow() }
    }

    func windowDidMove(_ notification: Notification) {
        defaults.set(Double(panel.frame.origin.x), forKey: "originX")
        defaults.set(Double(panel.frame.origin.y), forKey: "originY")
    }
}

// MARK: - Toolbar window (fixed at the left edge, vertically centred)

final class ToolbarController {
    private(set) var panel: GlassPanel?
    private let state: ChatState
    private var bag = Set<AnyCancellable>()

    init(state: ChatState, anchor: @escaping () -> NSScreen?) {
        self.state = state
        state.$showToolbar
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] visible in self?.setVisible(visible, screen: anchor()) }
            .store(in: &bag)

        state.$isCapturingRegion
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] capturing in self?.panel?.alphaValue = capturing ? 0 : 1 }
            .store(in: &bag)
    }

    private func setVisible(_ visible: Bool, screen: NSScreen?) {
        if !visible {
            guard let panel else { return }
            self.panel = nil
            var frame = panel.frame
            frame.origin.x -= 14
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                panel.animator().alphaValue = 0
                panel.animator().setFrame(frame, display: true)
            } completionHandler: {
                panel.orderOut(nil)
            }
            return
        }
        guard panel == nil, let screen = screen ?? NSScreen.main else { return }

        let size = ToolbarView.size
        let bar = GlassWindow.make(
            size: size, radius: size.width / 2, allowsKey: false, resizable: false, movable: false,
            root: ToolbarView(state: state))
        bar.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let visibleFrame = screen.visibleFrame
        let target = NSRect(
            x: visibleFrame.minX + 16, y: (visibleFrame.midY - size.height / 2).rounded(),
            width: size.width, height: size.height)
        var start = target
        start.origin.x -= 18
        bar.setFrame(start, display: false)
        bar.alphaValue = 0
        bar.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.24
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            bar.animator().alphaValue = 1
            bar.animator().setFrame(target, display: true)
        }
        panel = bar
    }
}

// MARK: - App delegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let state = ChatState()
    var controller: PanelController!
    var toolbar: ToolbarController!
    var hotKey: HotKey?
    var statusItem: NSStatusItem!
    private let defaults = UserDefaults.standard

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = PanelController(state: state)
        toolbar = ToolbarController(state: state) { [weak self] in
            guard let self else { return nil }
            return self.controller.panel.isVisible ? self.controller.panel.screen : PanelController.mouseScreen()
        }
        hotKey = HotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)) { [weak self] in
            self?.controller.toggle()
        }
        setupStatusItem()
        installKeyMonitor()

        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--ask"), i + 1 < args.count {
            controller.show(focus: true)
            state.input = args[i + 1]
            state.send()
        } else if args.contains("--peek") {
            // Visible, but the keyboard stays with whatever the user is doing.
            controller.show(focus: false)
        } else if args.contains("--show") || !defaults.bool(forKey: "launchedBefore") || hotKey?.registered == false {
            controller.show(focus: true)
        }
        defaults.set(true, forKey: "launchedBefore")
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller.show(focus: true)
        return false
    }

    // MARK: Keyboard inside the chat window

    private func installKeyMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.controller.panel else { return event }
            let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if event.keyCode == UInt16(kVK_Escape) && mods.isEmpty {
                // Esc closes one thing at a time: model box, then toolbar, then the chat window.
                if self.state.showModelBox {
                    self.state.showModelBox = false
                } else if self.state.showToolbar {
                    self.state.closeToolbar()
                } else {
                    self.controller.hide()
                }
                return nil
            }
            guard let key = event.charactersIgnoringModifiers?.lowercased() else { return event }
            if mods == .command {
                switch key {
                case "n": self.state.newChat(); return nil
                case "w": self.controller.hide(); return nil
                case "v": NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil); return nil
                case "c":
                    NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                    Clipboard.markOwn()
                    return nil
                case "x":
                    NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
                    Clipboard.markOwn()
                    return nil
                case "a": NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil); return nil
                case "z": NSApp.sendAction(Selector(("undo:")), to: nil, from: nil); return nil
                default: break
                }
            } else if mods == [.command, .shift], key == "z" {
                NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
                return nil
            }
            return event
        }
    }

    // MARK: Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "J"
        statusItem.button?.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        statusItem.button?.setAccessibilityLabel("Jarvis")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let open = NSMenuItem(title: "Jarvis öffnen", action: #selector(openPanel), keyEquivalent: " ")
        open.keyEquivalentModifierMask = [.option]
        open.target = self
        menu.addItem(open)

        let fresh = NSMenuItem(title: "Neuer Chat", action: #selector(newChat), keyEquivalent: "")
        fresh.target = self
        menu.addItem(fresh)

        menu.addItem(.separator())

        let tools = NSMenuItem(title: "Werkzeugleiste", action: #selector(toggleToolbar), keyEquivalent: "")
        tools.target = self
        tools.state = state.showToolbar ? .on : .off
        menu.addItem(tools)

        let share = NSMenuItem(title: "Bildschirm teilen", action: #selector(toggleShare), keyEquivalent: "")
        share.target = self
        share.state = state.isSharing ? .on : .off
        menu.addItem(share)

        if hotKey?.registered == false {
            menu.addItem(.separator())
            let warn = NSMenuItem(title: "⌥Leertaste ist von einer anderen App belegt", action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
        }

        menu.addItem(.separator())

        let login = NSMenuItem(title: "Beim Anmelden starten", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Jarvis beenden", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    @objc private func openPanel() { controller.show(focus: true) }

    @objc private func newChat() {
        state.newChat()
        controller.show(focus: true)
    }

    @objc private func toggleToolbar() {
        if state.showToolbar { state.closeToolbar() } else { state.showToolbar = true }
    }

    @objc private func toggleShare() {
        state.toggleShare()
        controller.show(focus: true)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Autostart konnte nicht geändert werden"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func quit() {
        state.stop()
        NSApp.terminate(nil)
    }
}

// MARK: - App-wide actions used by the views

enum AppActions {
    static func openSettings(pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Quits and starts the app again (macOS only applies a new screen recording permission after a restart).
    static func relaunch() {
        let path = Bundle.main.bundleURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.7; /usr/bin/open '\(path)' --args --show"]
        try? task.run()
        NSApp.terminate(nil)
    }
}
