import AppKit
import Combine
import Foundation

struct ChatMessage: Identifiable, Equatable {
    enum Role { case user, assistant }
    let id = UUID()
    var role: Role
    var text: String
    var isError = false
    /// Previews of the pictures that were sent along with this message.
    var thumbnails: [NSImage] = []
    /// Marked text that was sent along with this message.
    var quote: String?
}

/// Context waiting in the input field to be sent with the next question.
struct Attachment: Identifiable, Equatable {
    enum Kind: Equatable {
        case image(jpeg: Data, thumbnail: NSImage)
        case text(String)
    }
    let id = UUID()
    let kind: Kind
}

struct ModelChoice: Identifiable {
    let id: String
    let label: String
    let hint: String
}

/// Splits a byte stream into newline-terminated lines.
private final class LineBuffer {
    private var data = Data()
    func feed(_ chunk: Data) -> [Data] {
        data.append(chunk)
        var lines: [Data] = []
        while let newline = data.firstIndex(of: 0x0A) {
            lines.append(data.subdata(in: data.startIndex..<newline))
            data.removeSubrange(data.startIndex...newline)
        }
        return lines
    }
}

private final class TextBox {
    private let lock = NSLock()
    private var value = ""
    func append(_ s: String) { lock.lock(); value += s; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return value }
}

/// Conversation state. Talks to Claude through the locally installed `claude` CLI,
/// so it uses the login (and plan usage) that is already set up on this Mac.
final class ChatState: ObservableObject {
    /// Ordered from fastest to most capable: the stops of the model slider.
    static let models = [
        ModelChoice(id: "claude-haiku-5-5", label: "Haiku 5.5", hint: "Am schnellsten"),
        ModelChoice(id: "claude-sonnet-5-5", label: "Sonnet 5.5", hint: "Schnell und schlau"),
        ModelChoice(id: "claude-opus-5-5", label: "Opus 5.5", hint: "Stark bei Schwierigem"),
        ModelChoice(id: "claude-fable-5-2", label: "Fable 5.2", hint: "Am intelligentesten"),
    ]
    static let defaultModel = "claude-opus-5-5"
    /// Effort is not a setting any more: always medium.
    static let effort = "medium"

    enum Hint: Equatable {
        case screenRecording, accessibility
        /// A short notice, e.g. after handing the chat over to Claude.
        case info(String)
    }

    @Published var messages: [ChatMessage] = []
    @Published var input = ""
    @Published var attachments: [Attachment] = []
    @Published var isStreaming = false
    @Published var status: String?
    @Published var focusTick = 0
    @Published var compactHeight: CGFloat = 104
    @Published var hint: Hint?
    @Published var model: String { didSet { UserDefaults.standard.set(model, forKey: "model") } }

    // Windows around the chat
    @Published var showModelBox = false
    @Published var showToolbar = false
    var modelBoxClosedAt = Date.distantPast

    // Tools
    /// While on, every question is sent together with a fresh picture of the screen.
    @Published var isSharing = false
    /// While on, text marked in other apps lands in the input as context.
    @Published var isMarking = false
    /// True while the user is dragging out a screenshot area (our windows step aside).
    @Published var isCapturingRegion = false

    /// Set by the window controller: bring the chat window up (and optionally focus the input).
    var requestShow: ((_ focus: Bool) -> Void)?
    var requestHide: (() -> Void)?

    var isExpanded: Bool { !messages.isEmpty }
    var currentModel: ModelChoice { Self.models.first { $0.id == model } ?? Self.models[2] }
    var canSend: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }

    private let watcher = SelectionWatcher()
    private var sessionID: String?
    private var process: Process?
    private var run = 0

    init() {
        let saved = UserDefaults.standard.string(forKey: "model") ?? Self.defaultModel
        model = Self.models.contains { $0.id == saved } ? saved : Self.defaultModel
        watcher.onText = { [weak self] text in self?.setMarkedText(text) }
    }

    // MARK: Chat actions

    func send() {
        guard canSend, !isStreaming else { return }
        let typed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let question = typed.isEmpty ? "Erkläre mir das kurz." : typed

        var images: [Data] = []
        var thumbnails: [NSImage] = []
        var quote: String?
        for attachment in attachments {
            switch attachment.kind {
            case .image(let jpeg, let thumbnail):
                images.append(jpeg)
                thumbnails.append(thumbnail)
            case .text(let text):
                quote = text
            }
        }

        input = ""
        attachments = []
        showModelBox = false
        messages.append(ChatMessage(role: .user, text: question, thumbnails: thumbnails, quote: quote))
        messages.append(ChatMessage(role: .assistant, text: ""))
        isStreaming = true
        run += 1
        let thisRun = run

        var prompt = question
        if let quote {
            prompt = "Diesen Text habe ich gerade auf meinem Bildschirm markiert:\n\"\"\"\n\(quote)\n\"\"\"\n\n\(question)"
        }

        guard isSharing else {
            status = "Denkt nach"
            start(prompt: prompt, images: images, run: thisRun)
            return
        }

        status = "Schaut auf deinen Bildschirm"
        let target = ScreenCapture.currentTarget()
        Task { [weak self] in
            do {
                let shot = try await ScreenCapture.capture(target)
                await MainActor.run {
                    guard let self, self.run == thisRun, self.isStreaming else { return }
                    if let i = self.messages.lastIndex(where: { $0.role == .user }) {
                        self.messages[i].thumbnails.insert(shot.thumbnail, at: 0)
                    }
                    self.status = "Denkt nach"
                    self.start(prompt: prompt, images: [shot.jpeg] + images, run: thisRun)
                }
            } catch {
                await MainActor.run {
                    guard let self, self.run == thisRun, self.isStreaming else { return }
                    self.isSharing = false
                    if !ScreenCapture.hasPermission { self.hint = .screenRecording }
                    self.fail("Der Bildschirm konnte nicht aufgenommen werden. \(error.localizedDescription)")
                }
            }
        }
    }

    func stop() {
        guard isStreaming else { return }
        run += 1
        process?.terminate()
        if let i = messages.indices.last, messages[i].role == .assistant, messages[i].text.isEmpty {
            messages[i].text = "*Abgebrochen.*"
        }
        finish()
    }

    func newChat() {
        stop()
        messages = []
        sessionID = nil
        focusTick += 1
    }

    func removeAttachment(_ id: UUID) {
        attachments.removeAll { $0.id == id }
    }

    func toggleModelBox() {
        if showModelBox {
            showModelBox = false
        } else if Date().timeIntervalSince(modelBoxClosedAt) > 0.35 {
            // (A click on the pill while the box is open closes it first; do not reopen right away.)
            showModelBox = true
        }
    }

    // MARK: Toolbar actions

    /// 1. Drag out an area of the screen; the picture waits in the input as context.
    func captureRegion() {
        guard !isCapturingRegion else { return }
        guard ensureScreenPermission() else { return }
        isCapturingRegion = true
        ScreenCapture.captureRegion { [weak self] shot in
            guard let self else { return }
            self.isCapturingRegion = false
            guard let shot else { return }
            let images = self.attachments.filter { if case .image = $0.kind { return true } else { return false } }
            if images.count >= 4, let oldest = images.first { self.removeAttachment(oldest.id) }
            self.attachments.append(Attachment(kind: .image(jpeg: shot.jpeg, thumbnail: shot.thumbnail)))
            self.requestShow?(true)
        }
    }

    /// 2. Share the screen live: every question carries a fresh picture of it.
    func toggleShare() {
        if isSharing {
            isSharing = false
        } else if ensureScreenPermission() {
            isSharing = true
        }
    }

    /// 3. Mark text anywhere; it lands in the input as context.
    func toggleMarking() {
        if isMarking {
            isMarking = false
            watcher.stop()
            if hint == .accessibility { hint = nil }
            return
        }
        isMarking = true
        watcher.start()
        if !watcher.isTrusted {
            hint = .accessibility
            requestShow?(false)
        }
    }

    func closeToolbar() {
        if isMarking { toggleMarking() }
        showToolbar = false
    }

    private func ensureScreenPermission() -> Bool {
        if ScreenCapture.hasPermission {
            if hint == .screenRecording { hint = nil }
            return true
        }
        ScreenCapture.requestPermission()
        hint = .screenRecording
        requestShow?(true)
        return false
    }

    // MARK: Hand over to the Claude app

    /// The Claude app opens a new chat with this much text filled in (its own "Ask Claude" service uses the same link).
    private static let transferLimit = 12_000

    /// The conversation so far as plain text, ready to continue elsewhere.
    func transferText() -> String {
        var parts: [String] = []
        for message in messages {
            switch message.role {
            case .user:
                var block = "**Ich:** " + message.text
                if let quote = message.quote {
                    block += "\n\n> " + quote.replacingOccurrences(of: "\n", with: "\n> ")
                }
                if !message.thumbnails.isEmpty {
                    block += "\n\n_(Dazu gehörte ein Bildschirmfoto, das hier nicht enthalten ist.)_"
                }
                parts.append(block)
            case .assistant:
                guard !message.isError, !message.text.isEmpty else { continue }
                parts.append("**Jarvis:** " + message.text)
            }
        }

        var draft = input.trimmingCharacters(in: .whitespacesAndNewlines)
        for attachment in attachments {
            if case .text(let marked) = attachment.kind {
                draft = "> " + marked.replacingOccurrences(of: "\n", with: "\n> ") + (draft.isEmpty ? "" : "\n\n" + draft)
            }
        }
        guard !parts.isEmpty else { return draft }
        var text = "Ich habe dieses Gespräch mit meinem Assistenten Jarvis geführt und möchte hier daran anknüpfen.\n\n"
        text += parts.joined(separator: "\n\n")
        if !draft.isEmpty { text += "\n\n**Ich:** " + draft }
        return text
    }

    /// Link that makes the Claude app open a new chat, with `text` filled in when given.
    static func claudeURL(prefill text: String?) -> URL? {
        var components = URLComponents()
        components.scheme = "claude"
        components.host = "claude.ai"
        components.path = "/new"
        var items: [URLQueryItem] = []
        if let text, !text.isEmpty { items.append(URLQueryItem(name: "q", value: text)) }
        items.append(URLQueryItem(name: "surface", value: "chat"))
        components.queryItems = items
        // A literal "+" would arrive as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    /// Opens this conversation as a new chat in the Claude app. Short conversations are filled in
    /// directly; long ones wait in the clipboard. While the screen is shared, a fresh picture of it
    /// is put in the clipboard as well, ready to paste.
    func transferToClaude() {
        let text = transferText()
        let fits = text.utf8.count <= Self.transferLimit
        // (The link must not start with "/": the Claude app would read that as a command.)
        let prefill = fits && !text.hasPrefix("/") ? text : nil
        guard let url = Self.claudeURL(prefill: prefill), NSWorkspace.shared.urlForApplication(toOpen: url) != nil else {
            showInfo("Die Claude-App wurde auf diesem Mac nicht gefunden.")
            return
        }

        if prefill == nil, !text.isEmpty {
            Clipboard.copy(text)
            NSWorkspace.shared.open(url)
            showInfo("Der Chat liegt in der Zwischenablage. Drücke in Claude ⌘V, um ihn einzufügen.")
            return
        }

        guard isSharing, ScreenCapture.hasPermission else {
            NSWorkspace.shared.open(url)
            showInfo(text.isEmpty ? "Neuer Chat in Claude geöffnet." : "Der Chat wurde an Claude übergeben.")
            return
        }

        let target = ScreenCapture.currentTarget()
        Task { [weak self] in
            let shot = try? await ScreenCapture.capture(target)
            await MainActor.run {
                guard let self else { return }
                var copied = false
                if let shot, let image = NSImage(data: shot.jpeg) {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.writeObjects([image])
                    Clipboard.markOwn()
                }
                NSWorkspace.shared.open(url)
                self.showInfo(
                    copied
                        ? "An Claude übergeben. Ein Foto deines Bildschirms liegt in der Zwischenablage: in Claude ⌘V drücken."
                        : "Der Chat wurde an Claude übergeben.")
            }
        }
    }

    private func showInfo(_ text: String) {
        let notice = Hint.info(text)
        hint = notice
        requestShow?(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 9) { [weak self] in
            if self?.hint == notice { self?.hint = nil }
        }
    }

    private func setMarkedText(_ text: String) {
        let clipped = text.count > 12_000 ? String(text.prefix(12_000)) + " …" : text
        attachments.removeAll { if case .text = $0.kind { return true } else { return false } }
        attachments.append(Attachment(kind: .text(clipped)))
        if hint == .accessibility, watcher.isTrusted { hint = nil }
        requestShow?(false)
    }

    // MARK: Claude CLI

    /// Picks the newest `claude` binary on this Mac: the one the Claude desktop app keeps
    /// up to date, or a standalone Claude Code install, whichever has the higher version.
    private static func findClaude() -> String? {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var versioned: [(version: [Int], path: String)] = []

        func parse(_ name: String) -> [Int]? {
            let parts = name.split(separator: ".").map { Int($0) }
            guard parts.count >= 2, !parts.contains(where: { $0 == nil }) else { return nil }
            return parts.compactMap { $0 }
        }

        let desktopRoot = "\(home)/Library/Application Support/Claude/claude-code"
        for versionDir in (try? fm.contentsOfDirectory(atPath: desktopRoot)) ?? [] {
            guard let version = parse(versionDir) else { continue }
            let base = "\(desktopRoot)/\(versionDir)"
            for build in (try? fm.contentsOfDirectory(atPath: base)) ?? [] {
                let path = "\(base)/\(build)/claude.app/Contents/MacOS/claude"
                if fm.isExecutableFile(atPath: path) { versioned.append((version, path)) }
            }
        }

        let standaloneRoot = "\(home)/.local/share/claude/versions"
        for name in (try? fm.contentsOfDirectory(atPath: standaloneRoot)) ?? [] {
            guard let version = parse(name) else { continue }
            let path = "\(standaloneRoot)/\(name)"
            if fm.isExecutableFile(atPath: path) { versioned.append((version, path)) }
        }

        if let newest = versioned.max(by: { $0.version.lexicographicallyPrecedes($1.version) }) {
            return newest.path
        }

        let fallbacks = [
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
        return fallbacks.first { fm.isExecutableFile(atPath: $0) }
    }

    private static var workDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Jarvis", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var systemPrompt: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.dateStyle = .full
        return """
            Du bist Claude und trittst in dieser App unter dem Namen Jarvis auf: ein persönlicher Assistent \
            in einem kleinen, schwebenden Fenster auf dem Mac des Nutzers. \
            Antworte direkt und kompakt, ohne Einleitung, in der Sprache der Frage. \
            Das Fenster ist schmal: nutze kurze Absätze, Listen und Code-Blöcke, vermeide breite Tabellen. \
            Einer Nachricht können Bilder beiliegen: entweder der ganze Bildschirm des Nutzers im Moment der \
            Frage (dein eigenes Fenster ist darin ausgeblendet) oder ein Bereich, den er bewusst aufgenommen hat. \
            Ebenso kann markierter Text vom Bildschirm vorangestellt sein. Beziehe dich dann konkret darauf; \
            das jeweils neueste Bild zeigt den aktuellen Stand. \
            Für aktuelle Informationen kannst du im Web suchen. Heute ist \(formatter.string(from: Date())).
            """
    }

    private func start(prompt: String, images: [Data], run thisRun: Int) {
        guard let path = Self.findClaude() else {
            fail("Die Claude CLI wurde nicht gefunden. Öffne die Claude-App einmal oder installiere Claude Code.")
            return
        }

        var args = [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json",
            "--verbose", "--include-partial-messages",
            "--model", model,
            "--effort", Self.effort,
            "--system-prompt", Self.systemPrompt,
            "--setting-sources", "",
            "--strict-mcp-config",
        ]
        if let sessionID { args += ["--resume", sessionID] }
        args += ["--tools", "WebSearch,WebFetch", "--allowedTools", "WebSearch,WebFetch"]

        var content: [[String: Any]] = images.map { jpeg in
            [
                "type": "image",
                "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()],
            ]
        }
        content.append(["type": "text", "text": prompt])
        let envelope: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        guard var payload = try? JSONSerialization.data(withJSONObject: envelope) else {
            fail("Die Nachricht konnte nicht vorbereitet werden.")
            return
        }
        payload.append(0x0A)

        // Use the subscription login of the CLI, never an API key that happens to be in the environment.
        var env = ProcessInfo.processInfo.environment
        for key in env.keys where key.hasPrefix("ANTHROPIC_") || key.hasPrefix("CLAUDE") {
            env.removeValue(forKey: key)
        }
        env["PATH"] = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        proc.currentDirectoryURL = Self.workDirectory
        proc.environment = env
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        proc.standardInput = stdin
        proc.standardOutput = stdout
        proc.standardError = stderr

        let lines = LineBuffer()
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            for line in lines.feed(chunk) {
                guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                DispatchQueue.main.async { self?.handle(object, run: thisRun) }
            }
        }

        let errors = TextBox()
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            errors.append(String(decoding: chunk, as: UTF8.self))
        }

        proc.terminationHandler = { [weak self] finished in
            let code = finished.terminationStatus
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self?.processEnded(run: thisRun, code: code, stderr: errors.text)
            }
        }

        do {
            try proc.run()
        } catch {
            fail("Claude konnte nicht gestartet werden: \(error.localizedDescription)")
            return
        }
        process = proc

        DispatchQueue.global(qos: .userInitiated).async {
            let writer = stdin.fileHandleForWriting
            try? writer.write(contentsOf: payload)
            try? writer.close()
        }
    }

    private func handle(_ object: [String: Any], run eventRun: Int) {
        guard eventRun == run, isStreaming else { return }
        if let id = object["session_id"] as? String { sessionID = id }

        switch object["type"] as? String {
        case "stream_event":
            guard object["parent_tool_use_id"] is NSNull || object["parent_tool_use_id"] == nil,
                let event = object["event"] as? [String: Any],
                let kind = event["type"] as? String
            else { return }
            switch kind {
            case "message_start":
                // A follow-up message after a tool call continues the same answer.
                if let i = messages.indices.last, !messages[i].text.isEmpty, !messages[i].text.hasSuffix("\n\n") {
                    messages[i].text += "\n\n"
                }
            case "content_block_start":
                guard let block = event["content_block"] as? [String: Any] else { return }
                switch block["type"] as? String {
                case "thinking", "redacted_thinking":
                    status = "Denkt nach"
                case "tool_use", "server_tool_use":
                    let name = (block["name"] as? String ?? "").lowercased()
                    status = name.contains("fetch") ? "Liest Webseite" : "Sucht im Web"
                case "text":
                    status = nil
                default:
                    break
                }
            case "content_block_delta":
                guard let delta = event["delta"] as? [String: Any],
                    delta["type"] as? String == "text_delta",
                    let text = delta["text"] as? String,
                    let i = messages.indices.last
                else { return }
                messages[i].text += text
                if status != nil { status = nil }
            case "message_delta":
                if let delta = event["delta"] as? [String: Any],
                    delta["stop_reason"] as? String == "tool_use", status == nil
                {
                    status = "Sucht im Web"
                }
            default:
                break
            }

        case "result":
            let isError = object["is_error"] as? Bool ?? false
            let result = (object["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let i = messages.indices.last, messages[i].role == .assistant {
                if isError {
                    if messages[i].text.isEmpty {
                        messages[i].text = result.isEmpty ? "Unbekannter Fehler." : result
                        messages[i].isError = true
                    }
                    let lowered = result.lowercased()
                    if lowered.contains("session") || lowered.contains("conversation") { sessionID = nil }
                } else if messages[i].text.isEmpty {
                    messages[i].text = result.isEmpty ? "*(Keine Antwort)*" : result
                }
            }
            finish()

        default:
            break
        }
    }

    private func processEnded(run endedRun: Int, code: Int32, stderr: String) {
        guard endedRun == run, isStreaming else { return }
        if let i = messages.indices.last, messages[i].role == .assistant, messages[i].text.isEmpty {
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            messages[i].text = detail.isEmpty ? "Claude hat ohne Antwort beendet (Code \(code))." : String(detail.suffix(600))
            messages[i].isError = true
        }
        finish()
    }

    private func fail(_ text: String) {
        if let i = messages.indices.last, messages[i].role == .assistant {
            messages[i].text = text
            messages[i].isError = true
        }
        finish()
    }

    private func finish() {
        isStreaming = false
        status = nil
        process = nil
    }
}
