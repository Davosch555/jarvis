import AppKit
import SwiftUI

/// The text view behind the message field. Draws its own placeholder.
final class EditorTextView: NSTextView {
    var placeholder = "" {
        didSet { needsDisplay = true }
    }
    var onWidthChange: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText() else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? MessageEditor.font,
            .foregroundColor: NSColor.white.withAlphaComponent(0.72),
        ]
        let inset = textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0)
        let rect = NSRect(x: inset, y: textContainerInset.height, width: max(0, bounds.width - 2 * inset), height: bounds.height)
        (placeholder as NSString).draw(
            with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let oldWidth = frame.width
        super.setFrameSize(newSize)
        if abs(oldWidth - newSize.width) > 0.5 { onWidthChange?() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }
}

/// Keeps the text exactly as wide as the visible area, so lines wrap at the edge of the field.
final class EditorScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let document = documentView, abs(document.frame.width - contentSize.width) > 0.5 else { return }
        document.setFrameSize(NSSize(width: contentSize.width, height: document.frame.height))
    }
}

/// The message field: wraps long text, grows line by line with what you type and,
/// once it reaches `maxHeight`, scrolls inside instead of growing further.
/// Return sends; Shift+Return (or Option+Return) starts a new line.
struct MessageEditor: NSViewRepresentable {
    static let font = NSFont.systemFont(ofSize: 16)

    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String
    var focusTick: Int
    var maxHeight: CGFloat
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = EditorTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 20))
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = Self.font
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes[.paragraphStyle] = paragraph
        textView.textColor = NSColor.white.withAlphaComponent(0.96)
        textView.insertionPointColor = NSColor(Mint.glow)
        textView.selectedTextAttributes = [.backgroundColor: NSColor(Mint.glow).withAlphaComponent(0.32)]
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 4
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.string = text
        textView.placeholder = placeholder

        let coordinator = context.coordinator
        coordinator.textView = textView
        textView.onWidthChange = { [weak coordinator] in coordinator?.measure() }

        let scroll = EditorScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = textView
        DispatchQueue.main.async { coordinator.measure() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let textView = coordinator.textView else { return }
        if textView.string != text {
            textView.string = text
            textView.needsDisplay = true
            coordinator.measure()
        }
        if textView.placeholder != placeholder { textView.placeholder = placeholder }
        if coordinator.lastFocusTick != focusTick {
            coordinator.lastFocusTick = focusTick
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MessageEditor
        weak var textView: EditorTextView?
        var lastFocusTick = Int.min

        init(_ parent: MessageEditor) { self.parent = parent }

        /// Height the text needs right now, between one line and `maxHeight`.
        func measure() {
            guard let textView, let container = textView.textContainer, let manager = textView.layoutManager else { return }
            manager.ensureLayout(for: container)
            let oneLine = ceil(manager.defaultLineHeight(for: MessageEditor.font))
            let needed = ceil(manager.usedRect(for: container).height)
            let target = min(max(oneLine, needed), parent.maxHeight)
            guard abs(parent.height - target) > 0.5 else { return }
            DispatchQueue.main.async { [weak self] in self?.parent.height = target }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            parent.text = textView.string
            measure()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if textView.hasMarkedText() { return false }
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if flags.contains(.shift) || flags.contains(.option) {
                textView.insertNewlineIgnoringFieldEditor(nil)
            } else {
                parent.onSubmit()
            }
            return true
        }
    }
}
