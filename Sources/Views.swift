import AppKit
import SwiftUI

let kWindowRadius: CGFloat = 30
let kCardRadius: CGFloat = 22
let kOuterPad: CGFloat = 8

private struct CardHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - Chat window

struct RootView: View {
    @ObservedObject var state: ChatState

    var body: some View {
        VStack(spacing: 0) {
            if state.isExpanded {
                HeaderView(state: state)
                MessagesView(state: state)
            }
            InputCard(state: state)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: CardHeightKey.self, value: geo.size.height)
                    }
                )
                .padding(kOuterPad)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .onPreferenceChange(CardHeightKey.self) { height in
            let total = ceil(height + 2 * kOuterPad)
            guard height > 0, abs(total - state.compactHeight) > 0.5 else { return }
            DispatchQueue.main.async { state.compactHeight = total }
        }
        .background(GlassSurface(radius: kWindowRadius, live: state.isSharing))
        .background(DragArea())
        .ignoresSafeArea()
    }
}

/// Lets empty areas of the window drag it around.
struct DragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

struct LivePill: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                PulseDot()
                Text("LIVE")
                    .font(.system(size: 9.5, weight: .heavy))
                    .kerning(0.9)
            }
            .foregroundStyle(Mint.glow)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Mint.glow.opacity(0.14)))
            .overlay(Capsule().strokeBorder(Mint.glow.opacity(0.55), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(L("Dein Bildschirm wird bei jeder Frage mitgeschickt. Klicken zum Beenden.", "Your screen is sent with every question. Click to stop."))
    }
}

struct HeaderView: View {
    @ObservedObject var state: ChatState

    var body: some View {
        HStack(spacing: 8) {
            Text("Jarvis")
                .font(.system(size: 14, weight: .semibold))
                .kerning(0.2)
                .foregroundStyle(Color.white.opacity(0.92))
            if state.isSharing {
                LivePill { state.toggleShare() }
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
            Spacer(minLength: 0)
            GlassCircleButton(symbol: "square.and.pencil", size: 26, help: L("Neuer Chat (⌘N)", "New chat (⌘N)")) { state.newChat() }
            GlassCircleButton(symbol: "xmark", size: 26, help: L("Ausblenden (Esc)", "Hide (Esc)")) { state.requestHide?() }
        }
        .padding(.leading, 18)
        .padding(.trailing, 11)
        .frame(height: 44)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: state.isSharing)
    }
}

// MARK: - Messages

struct MessagesView: View {
    @ObservedObject var state: ChatState

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(state.messages) { message in
                        MessageView(
                            message: message,
                            streaming: state.isStreaming && message.id == state.messages.last?.id
                        )
                        .equatable()
                    }
                    if state.isStreaming, let status = state.status {
                        StatusRow(text: status)
                            .transition(.opacity)
                    }
                    Color.clear.frame(height: 2).id("bottom")
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.easeInOut(duration: 0.25), value: state.status)
            }
            .defaultScrollAnchor(.bottom)
            .scrollIndicators(.never)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.04),
                        .init(color: .black, location: 0.97),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom)
            )
            .onChange(of: state.messages.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
        .frame(minHeight: 0, maxHeight: .infinity)
    }
}

struct StatusRow: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ThinkingDots()
            Text(text)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.66))
        }
        .padding(.vertical, 2)
    }
}

struct QuoteView: View {
    let text: String
    var lines = 3

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Mint.glow.opacity(0.85))
                .frame(width: 2.5)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.74))
                .lineLimit(lines)
                .multilineTextAlignment(.leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct MessageView: View, Equatable {
    let message: ChatMessage
    let streaming: Bool
    @State private var hover = false
    @State private var copied = false

    static func == (lhs: MessageView, rhs: MessageView) -> Bool {
        lhs.message == rhs.message && lhs.streaming == rhs.streaming
    }

    var body: some View {
        switch message.role {
        case .user:
            HStack(spacing: 0) {
                Spacer(minLength: 36)
                VStack(alignment: .trailing, spacing: 6) {
                    if !message.thumbnails.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array(message.thumbnails.enumerated()), id: \.offset) { _, thumbnail in
                                Image(nsImage: thumbnail)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: 124, maxHeight: 84)
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .strokeBorder(Mint.glow.opacity(0.65), lineWidth: 1)
                                    )
                            }
                        }
                    }
                    if let quote = message.quote {
                        QuoteView(text: quote)
                            .frame(maxWidth: 300, alignment: .trailing)
                    }
                    Text(message.text)
                        .font(.system(size: 14))
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .modifier(GlassControl(shape: RoundedRectangle(cornerRadius: 17, style: .continuous)))
                }
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 4) {
                if message.isError {
                    Label {
                        Text(message.text).textSelection(.enabled)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(Color.orange)
                } else {
                    MarkdownView(text: message.text)
                }
                if !streaming && !message.text.isEmpty && !message.isError {
                    Button {
                        Clipboard.copy(message.text)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(copied ? Mint.glow : Color.white.opacity(0.5))
                            .frame(width: 22, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("Antwort kopieren", "Copy answer"))
                    .opacity(hover || copied ? 1 : 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onHover { hover = $0 }
        }
    }
}

// MARK: - Input

struct InputCard: View {
    @ObservedObject var state: ChatState
    @State private var editorHeight: CGFloat = 20

    private var placeholder: String {
        if !state.attachments.isEmpty { return L("Frag etwas dazu …", "Ask about this …") }
        if state.isSharing { return L("Frag etwas zu deinem Bildschirm …", "Ask about your screen …") }
        return state.isExpanded ? L("Antworten …", "Reply …") : L("Frag irgendwas …", "Ask anything …")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: kCardRadius, style: .continuous)

        VStack(alignment: .leading, spacing: 10) {
            if let hint = state.hint {
                HintView(state: state, hint: hint)
            }

            if !state.attachments.isEmpty {
                AttachmentStrip(state: state)
            }

            // Grows line by line up to about ten lines, then scrolls inside.
            MessageEditor(
                text: $state.input, height: $editorHeight, placeholder: placeholder,
                focusTick: state.focusTick, maxHeight: 200
            ) {
                state.send()
            }
            .frame(height: editorHeight)

            HStack(spacing: 6) {
                GlassCircleButton(
                    symbol: "rectangle.leadinghalf.inset.filled",
                    selected: state.showToolbar,
                    help: state.showToolbar
                        ? L("Werkzeugleiste schließen", "Close toolbar")
                        : L("Werkzeugleiste: Screenshot, Bildschirm teilen, Text markieren", "Toolbar: screenshot, share screen, mark text")
                ) {
                    if state.showToolbar { state.closeToolbar() } else { state.showToolbar = true }
                }

                Spacer(minLength: 0)

                ModelPill(title: state.currentModel.label, open: state.showModelBox) { state.toggleModelBox() }

                Button {
                    if state.isStreaming { state.stop() } else { state.send() }
                    state.focusTick += 1
                } label: {
                    Image(systemName: state.isStreaming ? "stop.fill" : "arrow.up")
                        .font(.system(size: state.isStreaming ? 10 : 13.5, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.85))
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(0.94)))
                        .contentShape(Circle())
                }
                .buttonStyle(LiquidPress())
                .disabled(!state.canSend && !state.isStreaming)
                .opacity(state.canSend || state.isStreaming ? 1 : 0.28)
                .help(state.isStreaming ? L("Stoppen", "Stop") : L("Senden (↩)", "Send (↩)"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 14)
        .padding(.bottom, 10)
        // In a conversation the input is its own drop of glass on the pane; as the bare bar it is the pane itself.
        .background(
            shape.fill(
                LinearGradient(
                    colors: [Color.white.opacity(0.16), Color.white.opacity(0.07)],
                    startPoint: .top, endPoint: .bottom)
            )
            .opacity(state.isExpanded ? 1 : 0)
        )
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.70), location: 0),
                        .init(color: Color.white.opacity(0.16), location: 0.5),
                        .init(color: Color.white.opacity(0.30), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom),
                lineWidth: 0.9
            )
            .opacity(state.isExpanded ? 1 : 0)
        )
        .overlay {
            if state.isStreaming { StreamGlow().transition(.opacity) }
        }
        .animation(.easeInOut(duration: 0.35), value: state.isStreaming)
    }
}

struct ModelPill: View {
    let title: String
    let open: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .opacity(0.8)
            }
            .foregroundStyle(Color.white.opacity(0.92))
            .padding(.leading, 13)
            .padding(.trailing, 11)
            .frame(height: 32)
            .modifier(GlassControl(shape: Capsule(), selected: open, hover: hover))
            .contentShape(Capsule())
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: open)
        }
        .buttonStyle(LiquidPress())
        .onHover { hover = $0 }
        .help(L("Modell wählen", "Choose model"))
    }
}

struct AttachmentStrip: View {
    @ObservedObject var state: ChatState

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(state.attachments) { attachment in
                    AttachmentChip(attachment: attachment) { state.removeAttachment(attachment.id) }
                }
            }
            .padding(.horizontal, 2)
            .padding(.top, 5)
        }
    }
}

struct AttachmentChip: View {
    let attachment: Attachment
    let remove: () -> Void

    var body: some View {
        Group {
            switch attachment.kind {
            case .image(_, let thumbnail):
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 74, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Mint.glow.opacity(0.7), lineWidth: 1)
                    )
            case .text(let text):
                HStack(spacing: 7) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Mint.glow)
                    Text(text.replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.8))
                        .lineLimit(2)
                        .frame(maxWidth: 230, alignment: .leading)
                }
                .padding(.horizontal, 11)
                .frame(height: 50)
                .modifier(GlassControl(shape: RoundedRectangle(cornerRadius: 12, style: .continuous)))
            }
        }
        .overlay(alignment: .topTrailing) {
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .heavy))
                    .foregroundStyle(Color.black.opacity(0.8))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.white.opacity(0.92)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .offset(x: 5, y: -5)
            .help(L("Entfernen", "Remove"))
        }
    }
}

struct HintView: View {
    @ObservedObject var state: ChatState
    let hint: ChatState.Hint

    private var message: String {
        switch hint {
        case .screenRecording:
            return L(
                "Damit Jarvis deinen Bildschirm sehen kann, erlaube „Jarvis“ unter Systemeinstellungen → Datenschutz & Sicherheit → Bildschirmaufnahme. Danach einmal neu starten.",
                "To let Jarvis see your screen, allow “Jarvis” under System Settings → Privacy & Security → Screen Recording. Then restart it once.")
        case .accessibility:
            return L(
                "Markiere Text und drücke ⌘C, dann landet er hier. Mit der Erlaubnis unter Datenschutz & Sicherheit → Bedienungshilfen reicht das Markieren allein.",
                "Select text and press ⌘C, and it lands here. With the permission under Privacy & Security → Accessibility, selecting alone is enough.")
        case .needsClaudeCode:
            return L(
                "Jarvis braucht Claude Code: Installiere es, melde dich einmal an und klicke dann auf „Erneut versuchen“.",
                "Jarvis needs Claude Code: install it, sign in once, then click “Try again”.")
        case .needsLogin:
            return L(
                "Jarvis ist noch nicht mit Claude verbunden: Klicke auf „Claude verbinden“, melde dich im Terminal an (falls nötig mit /login) und klicke dann auf „Erneut versuchen“.",
                "Jarvis isn’t connected to Claude yet: click “Connect Claude”, sign in in Terminal (type /login if it doesn’t ask), then click “Try again”.")
        case .info(let text):
            return text
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.74))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                switch hint {
                case .screenRecording:
                    GlassTextButton(title: L("Einstellungen öffnen", "Open Settings")) { AppActions.openSettings(pane: "Privacy_ScreenCapture") }
                case .accessibility:
                    GlassTextButton(title: L("Einstellungen öffnen", "Open Settings")) { AppActions.openSettings(pane: "Privacy_Accessibility") }
                case .needsClaudeCode:
                    GlassTextButton(title: L("Claude Code holen", "Get Claude Code")) { AppActions.openClaudeCodePage() }
                    GlassTextButton(title: L("Erneut versuchen", "Try again")) { state.retryAfterSetup() }
                case .needsLogin:
                    GlassTextButton(title: L("Claude verbinden", "Connect Claude")) { state.connectClaude() }
                    GlassTextButton(title: L("Erneut versuchen", "Try again")) { state.retryAfterSetup() }
                case .info:
                    EmptyView()
                }
                if hint == .screenRecording {
                    GlassTextButton(title: L("Neu starten", "Restart")) { AppActions.relaunch() }
                }
                Spacer(minLength: 0)
                GlassCircleButton(symbol: "xmark", size: 22, help: L("Hinweis schließen", "Close notice")) { state.hint = nil }
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 2)
    }
}

/// Soft mint light that drifts slowly around the input while Jarvis is answering.
struct StreamGlow: View {
    private let colors: [Color] = [
        Mint.glow, Mint.glow.opacity(0.15), Mint.ice.opacity(0.9), Mint.aqua.opacity(0.2), Mint.glow,
    ]

    var body: some View {
        TimelineView(.animation) { context in
            let seconds = context.date.timeIntervalSinceReferenceDate
            let angle = Angle.degrees((seconds * 26).truncatingRemainder(dividingBy: 360))
            let breath = 0.5 + 0.5 * sin(seconds * 0.9)
            let gradient = AngularGradient(colors: colors, center: .center, angle: angle)
            let shape = RoundedRectangle(cornerRadius: kCardRadius, style: .continuous)
            ZStack {
                shape.strokeBorder(gradient, lineWidth: 3).blur(radius: 7).opacity(0.32 + 0.22 * breath)
                shape.strokeBorder(gradient, lineWidth: 1).opacity(0.70)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Model box (small floating window above the model pill)

struct ModelBoxView: View {
    @ObservedObject var state: ChatState
    static let size = NSSize(width: 236, height: 108)

    var body: some View {
        VStack(spacing: 11) {
            VStack(spacing: 2) {
                Text(state.currentModel.label)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .contentTransition(.opacity)
                Text(state.currentModel.hint)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .contentTransition(.opacity)
            }
            .animation(.easeInOut(duration: 0.18), value: state.model)

            StepSlider(ids: ChatState.models.map(\.id), selection: $state.model)
        }
        .padding(.horizontal, 15)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(GlassSurface(radius: 26))
    }
}

// MARK: - Toolbar (fixed at the left edge of the screen)

struct ToolbarView: View {
    @ObservedObject var state: ChatState
    static let size = NSSize(width: 60, height: 272)

    var body: some View {
        VStack(spacing: 8) {
            // The one that stands out: hand the conversation over to the Claude app.
            GlassCircleButton(
                symbol: "arrow.up.forward.app", glyph: ClaudeMark.image, prominent: true, size: 42,
                help: L(
                    "An Claude übergeben: öffnet diesen Chat als neuen Chat in der Claude-App",
                    "Hand over to Claude: opens this chat as a new chat in the Claude app")
            ) { state.transferToClaude() }

            GlassCircleButton(
                symbol: "camera.viewfinder", size: 42,
                help: L(
                    "Bereich aufnehmen: der Screenshot landet als Kontext im Chat",
                    "Capture an area: the screenshot lands in the chat as context")
            ) { state.captureRegion() }

            GlassCircleButton(
                symbol: state.isSharing ? "dot.radiowaves.left.and.right" : "display",
                active: state.isSharing, size: 42,
                help: state.isSharing
                    ? L("Bildschirm teilen beenden", "Stop sharing the screen") : L("Bildschirm live teilen", "Share the screen live")
            ) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { state.toggleShare() }
            }

            GlassCircleButton(
                symbol: "character.cursor.ibeam",
                active: state.isMarking, size: 42,
                help: state.isMarking
                    ? L("Text markieren beenden", "Stop marking text")
                    : L("Text markieren: markierter Text landet als Kontext im Chat", "Mark text: selected text lands in the chat as context")
            ) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { state.toggleMarking() }
            }

            Capsule()
                .fill(Color.white.opacity(0.16))
                .frame(width: 20, height: 1)
                .padding(.vertical, 2)

            GlassCircleButton(symbol: "xmark", size: 30, help: L("Werkzeugleiste schließen", "Close toolbar")) { state.closeToolbar() }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(GlassSurface(radius: Self.size.width / 2))
    }
}
