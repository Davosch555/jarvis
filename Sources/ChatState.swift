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
        ModelChoice(id: "claude-haiku-5-5", label: "Haiku 5.5", hint: L("Am schnellsten", "Fastest")),
        ModelChoice(id: "claude-sonnet-5-5", label: "Sonnet 5.5", hint: L("Schnell und schlau", "Fast and smart")),
        ModelChoice(id: "claude-opus-5-5", label: "Opus 5.5", hint: L("Stark bei Schwierigem", "Strong on hard problems")),
        ModelChoice(id: "claude-fable-5-2", label: "Fable 5.2", hint: L("Am intelligentesten", "Most intelligent")),
    ]
    static let defaultModel = "claude-opus-5-5"
    /// Effort is not a setting any more: always medium.
    static let effort = "medium"

    enum Hint: Equatable {
        case screenRecording, accessibility
        /// Setup: no `claude` command line tool on this Mac.
        case needsClaudeCode
        /// Setup: the `claude` tool is there but not signed in.
        case needsLogin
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
    /// The newest `claude` process, kept after its answer so a chat's transcript is only deleted once it has exited.
    private var lastProcess: Process?
    private var run = 0

    // Per chat (reset by New Chat)
    /// True once a question in this chat carried a screenshot, a live screen picture or marked text.
    /// From then on web pages may only be fetched from sites the user named in their own messages.
    private var hasPrivateContext = false
    /// Hosts of web addresses the user typed in this chat (never from marked text, pictures or answers).
    private var typedHosts: [String] = []
    /// Every session id the CLI reported in this chat; their transcripts are deleted when the chat ends.
    private var chatSessionIDs = Set<String>()

    /// What was sent in the running question, so it can go back into the input if Claude needs setting up first.
    private struct Pending {
        let run: Int
        let text: String
        let attachments: [Attachment]
        let sessionID: String?
    }
    private var pending: Pending?

    init() {
        let saved = UserDefaults.standard.string(forKey: "model") ?? Self.defaultModel
        model = Self.models.contains { $0.id == saved } ? saved : Self.defaultModel
        watcher.onText = { [weak self] text in self?.setMarkedText(text) }
    }

    // MARK: Chat actions

    func send() {
        guard canSend, !isStreaming else { return }
        let typed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let question = typed.isEmpty ? L("Erkläre mir das kurz.", "Briefly explain this.") : typed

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

        if !attachments.isEmpty || isSharing { hasPrivateContext = true }
        for host in Self.hosts(typedIn: typed) where !typedHosts.contains(host) { typedHosts.append(host) }

        run += 1
        let thisRun = run
        pending = Pending(run: thisRun, text: typed, attachments: attachments, sessionID: sessionID)
        if hint == .needsClaudeCode || hint == .needsLogin { hint = nil }

        input = ""
        attachments = []
        showModelBox = false
        messages.append(ChatMessage(role: .user, text: question, thumbnails: thumbnails, quote: quote))
        messages.append(ChatMessage(role: .assistant, text: ""))
        isStreaming = true

        var prompt = question
        if let quote {
            prompt = L("Diesen Text habe ich gerade auf meinem Bildschirm markiert:", "I just selected this text on my screen:")
                + "\n\"\"\"\n\(quote)\n\"\"\"\n\n\(question)"
        }

        guard isSharing else {
            status = L("Denkt nach", "Thinking")
            start(prompt: prompt, images: images, run: thisRun)
            return
        }

        status = L("Schaut auf deinen Bildschirm", "Looking at your screen")
        let target = ScreenCapture.currentTarget()
        Task { [weak self] in
            do {
                let shot = try await ScreenCapture.capture(target)
                await MainActor.run {
                    guard let self, self.run == thisRun, self.isStreaming else { return }
                    if let i = self.messages.lastIndex(where: { $0.role == .user }) {
                        self.messages[i].thumbnails.insert(shot.thumbnail, at: 0)
                    }
                    self.status = L("Denkt nach", "Thinking")
                    self.start(prompt: prompt, images: [shot.jpeg] + images, run: thisRun)
                }
            } catch {
                await MainActor.run {
                    guard let self, self.run == thisRun, self.isStreaming else { return }
                    self.isSharing = false
                    if !ScreenCapture.hasPermission { self.hint = .screenRecording }
                    self.fail(L("Der Bildschirm konnte nicht aufgenommen werden.", "Couldn't capture the screen.")
                        + " \(error.localizedDescription)")
                }
            }
        }
    }

    func stop() {
        guard isStreaming else { return }
        run += 1
        process?.terminate()
        if let i = messages.indices.last, messages[i].role == .assistant, messages[i].text.isEmpty {
            messages[i].text = L("*Abgebrochen.*", "*Stopped.*")
        }
        finish()
    }

    func newChat() {
        let ended = chatSessionIDs, child = lastProcess
        stop()
        messages = []
        sessionID = nil
        hasPrivateContext = false
        typedHosts = []
        chatSessionIDs = []
        lastProcess = nil
        focusTick += 1
        guard !ended.isEmpty else { return }
        let folder = Self.workDirectory
        DispatchQueue.global(qos: .utility).async {
            Transcript.waitForExit(child)
            Transcript.remove(sessionIDs: ended, workDirectory: folder)
        }
    }

    /// On quit: stop `claude`, wait for it to exit, then delete this chat's transcripts.
    func endForQuit() {
        stop()
        Transcript.waitForExit(lastProcess)
        Transcript.remove(sessionIDs: chatSessionIDs, workDirectory: Self.workDirectory)
    }

    /// Hosts of http(s) addresses in text the user typed: lowercase, letters, digits, dots and dashes only.
    static func hosts(typedIn text: String) -> [String] {
        guard !text.isEmpty, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return [] }
        var hosts: [String] = []
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                var host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host?.lowercased()
            else { continue }
            if host.hasSuffix(".") { host.removeLast() }
            guard host.contains("."), host.range(of: "^[a-z0-9.-]+$", options: .regularExpression) != nil,
                !hosts.contains(host)
            else { continue }
            hosts.append(host)
        }
        return hosts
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
                var block = L("**Ich:** ", "**Me:** ") + message.text
                if let quote = message.quote {
                    block += "\n\n> " + quote.replacingOccurrences(of: "\n", with: "\n> ")
                }
                if !message.thumbnails.isEmpty {
                    block += L(
                        "\n\n_(Dazu gehörte ein Bildschirmfoto, das hier nicht enthalten ist.)_",
                        "\n\n_(This came with a screenshot that is not included here.)_")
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
        var text = L(
            "Ich habe dieses Gespräch mit meinem Assistenten Jarvis geführt und möchte hier daran anknüpfen.\n\n",
            "I had this conversation with my assistant Jarvis and would like to continue it here.\n\n")
        text += parts.joined(separator: "\n\n")
        if !draft.isEmpty { text += "\n\n" + L("**Ich:** ", "**Me:** ") + draft }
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
            showInfo(L("Die Claude-App wurde auf diesem Mac nicht gefunden.", "The Claude app wasn't found on this Mac."))
            return
        }

        if prefill == nil, !text.isEmpty {
            Clipboard.copy(text)
            NSWorkspace.shared.open(url)
            showInfo(L(
                "Der Chat liegt in der Zwischenablage. Drücke in Claude ⌘V, um ihn einzufügen.",
                "The chat is in the clipboard. Press ⌘V in Claude to paste it."))
            return
        }

        guard isSharing, ScreenCapture.hasPermission else {
            NSWorkspace.shared.open(url)
            showInfo(
                text.isEmpty
                    ? L("Neuer Chat in Claude geöffnet.", "Opened a new chat in Claude.")
                    : L("Der Chat wurde an Claude übergeben.", "Handed the chat over to Claude."))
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
                        ? L(
                            "An Claude übergeben. Ein Foto deines Bildschirms liegt in der Zwischenablage: in Claude ⌘V drücken.",
                            "Handed over to Claude. A picture of your screen is in the clipboard: press ⌘V in Claude.")
                        : L("Der Chat wurde an Claude übergeben.", "Handed the chat over to Claude."))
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

    // MARK: First-run setup

    /// Cheap check (no network): shows the "needs Claude Code" card when there is no `claude` tool
    /// on this Mac, and takes it away again once there is one.
    func checkClaudeInstalled() {
        let found = Self.findClaude() != nil
        if !found, hint != .needsLogin {
            hint = .needsClaudeCode
        } else if found, hint == .needsClaudeCode {
            hint = nil
        }
    }

    /// Opens Terminal with the `claude` tool started interactively, so the user can sign in there.
    func connectClaude() {
        guard let path = Self.findClaude() else {
            hint = .needsClaudeCode
            return
        }
        if !ClaudeSetup.openSignIn(claudePath: path) { NSSound.beep() }
    }

    /// "Try again" on a setup card: sends the question that is back in the input (if any).
    func retryAfterSetup() {
        guard Self.findClaude() != nil else {
            hint = .needsClaudeCode
            NSSound.beep()
            return
        }
        hint = nil
        if canSend && !isStreaming {
            send()
        } else {
            focusTick += 1
        }
    }

    /// Claude cannot answer until it is set up: take the question back out of the chat, put it
    /// into the input field again, and show the matching setup card instead of an error.
    private func needsSetup(_ card: Hint, run failedRun: Int) {
        if let i = messages.indices.last, messages[i].role == .assistant { messages.remove(at: i) }
        if let i = messages.indices.last, messages[i].role == .user { messages.remove(at: i) }
        if let pending, pending.run == failedRun {
            if input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { input = pending.text }
            if attachments.isEmpty { attachments = pending.attachments }
            sessionID = pending.sessionID
        }
        if messages.isEmpty { sessionID = nil }
        pending = nil
        hint = card
        finish()
        requestShow?(true)
    }

    // MARK: Claude CLI

    /// Picks the newest `claude` binary on this Mac: the one the Claude desktop app keeps
    /// up to date, or a standalone Claude Code install, whichever has the higher version.
    static func findClaude() -> String? {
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

    private static func systemPrompt(restricted: Bool) -> String {
        let limit = !restricted ? "" : " " + L(
            "Webseiten kannst du nur von Websites öffnen, die der Nutzer in diesem Chat selbst genannt hat; wird das Öffnen einer Seite abgelehnt, sag das in einem kurzen Satz und antworte mit Hilfe der Websuche.",
            "You can only open pages from sites the user named themselves in this chat; if opening a page is refused, say so in one short sentence and answer from web search.")
        return basePrompt + limit
    }

    private static var basePrompt: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: Language.isGerman ? "de_DE" : "en_US")
        formatter.dateStyle = .full
        let today = formatter.string(from: Date())
        guard Language.isGerman else {
            return """
                You are Claude, appearing in this app under the name Jarvis: a personal assistant \
                in a small floating window on the user's Mac. \
                Answer directly and concisely, without preamble, in the language the user writes in \
                (not the language of marked text or screen content; if unclear, English). \
                The window is narrow: use short paragraphs, lists and code blocks, avoid wide tables. \
                A message can come with pictures: either the user's whole screen at the moment of the \
                question (your own window is hidden in it) or an area they deliberately captured. \
                Marked text from the screen can also be put in front of the question. Then refer to it specifically; \
                the newest picture always shows the current state. \
                You can search the web for current information. Today is \(today).
                """
        }
        return """
            Du bist Claude und trittst in dieser App unter dem Namen Jarvis auf: ein persönlicher Assistent \
            in einem kleinen, schwebenden Fenster auf dem Mac des Nutzers. \
            Antworte direkt und kompakt, ohne Einleitung, in der Sprache, in der der Nutzer schreibt \
            (nicht in der Sprache von markiertem Text oder Bildschirminhalten; im Zweifel Deutsch). \
            Das Fenster ist schmal: nutze kurze Absätze, Listen und Code-Blöcke, vermeide breite Tabellen. \
            Einer Nachricht können Bilder beiliegen: entweder der ganze Bildschirm des Nutzers im Moment der \
            Frage (dein eigenes Fenster ist darin ausgeblendet) oder ein Bereich, den er bewusst aufgenommen hat. \
            Ebenso kann markierter Text vom Bildschirm vorangestellt sein. Beziehe dich dann konkret darauf; \
            das jeweils neueste Bild zeigt den aktuellen Stand. \
            Für aktuelle Informationen kannst du im Web suchen. Heute ist \(today).
            """
    }

    private func start(prompt: String, images: [Data], run thisRun: Int) {
        guard let path = Self.findClaude() else {
            needsSetup(.needsClaudeCode, run: thisRun)
            return
        }

        var args = [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json",
            "--verbose", "--include-partial-messages",
            "--model", model,
            "--effort", Self.effort,
            "--system-prompt", Self.systemPrompt(restricted: hasPrivateContext),
            "--setting-sources", "",
            "--strict-mcp-config",
        ]
        if let sessionID { args += ["--resume", sessionID] }
        args += ["--tools", "WebSearch,WebFetch", "--allowedTools"]
        if hasPrivateContext {
            // Screen content is in this chat: fetching only from hosts the user typed, so a page
            // cannot get it sent to an address of its choosing. (Each rule is its own argument; no shell.)
            args += ["WebSearch"] + typedHosts.map { "WebFetch(domain:\($0))" }
        } else {
            args += ["WebSearch,WebFetch"]
        }

        var content: [[String: Any]] = images.map { jpeg in
            [
                "type": "image",
                "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()],
            ]
        }
        content.append(["type": "text", "text": prompt])
        let envelope: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        guard var payload = try? JSONSerialization.data(withJSONObject: envelope) else {
            fail(L("Die Nachricht konnte nicht vorbereitet werden.", "Couldn't prepare the message."))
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
            fail(L("Claude konnte nicht gestartet werden: ", "Couldn't start Claude: ") + error.localizedDescription)
            return
        }
        process = proc
        lastProcess = proc

        DispatchQueue.global(qos: .userInitiated).async {
            let writer = stdin.fileHandleForWriting
            try? writer.write(contentsOf: payload)
            try? writer.close()
        }
    }

    private func handle(_ object: [String: Any], run eventRun: Int) {
        // Remembered even for a stopped run: the CLI may already have started its transcript.
        let reportedID = object["session_id"] as? String
        if let reportedID { chatSessionIDs.insert(reportedID) }
        guard eventRun == run, isStreaming else { return }
        if let reportedID { sessionID = reportedID }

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
            if isError, ClaudeSetup.isSignInProblem(result),
                let i = messages.indices.last, messages[i].role == .assistant, messages[i].text.isEmpty
            {
                needsSetup(.needsLogin, run: eventRun)
                return
            }
            if let i = messages.indices.last, messages[i].role == .assistant {
                if isError {
                    if messages[i].text.isEmpty {
                        messages[i].text = result.isEmpty ? L("Unbekannter Fehler.", "Unknown error.") : result
                        messages[i].isError = true
                    }
                    let lowered = result.lowercased()
                    if lowered.contains("session") || lowered.contains("conversation") { sessionID = nil }
                } else if messages[i].text.isEmpty {
                    messages[i].text = result.isEmpty ? L("*(Keine Antwort)*", "*(No answer)*") : result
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
            if ClaudeSetup.isSignInProblem(detail) {
                needsSetup(.needsLogin, run: endedRun)
                return
            }
            messages[i].text = detail.isEmpty
                ? L("Claude hat ohne Antwort beendet (Code \(code)).", "Claude exited without an answer (code \(code)).")
                : String(detail.suffix(600))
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

// MARK: - Connecting Claude for the first time

enum ClaudeSetup {
    /// True when an error from the `claude` tool means it is not signed in, e.g.
    /// "Not logged in · Please run /login". Kept loose on purpose, the wording may change.
    static func isSignInProblem(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return ["not logged in", "not signed in", "/login", "please log in", "please sign in"]
            .contains { lowered.contains($0) }
    }

    /// Wraps `text` in single quotes for the shell; a single quote inside becomes '\''.
    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The script Terminal runs: start `claude` interactively (its first start walks through the sign-in).
    /// The quoted path is the only thing put into it.
    static func signInScript(claudePath: String) -> String {
        """
        #!/bin/sh
        # Written by Jarvis: starts Claude Code so you can sign in. Close this window when you are done.
        cd "$(dirname "$0")" || exit 1
        rm -f -- "$0"
        unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CONFIG_DIR
        exec \(shellQuoted(claudePath))

        """
    }

    /// Writes the script into a fresh temporary folder and opens it, which starts it in Terminal.
    static func openSignIn(claudePath: String) -> Bool {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("Jarvis-\(UUID().uuidString)", isDirectory: true)
        let script = dir.appendingPathComponent("Connect Claude.command")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try signInScript(claudePath: claudePath).write(to: script, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch {
            return false
        }
        return NSWorkspace.shared.open(script)
    }
}
