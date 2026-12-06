import AppKit

// If `claude` exits before reading the whole question, writing to its stdin must fail, not kill Jarvis.
signal(SIGPIPE, SIG_IGN)

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// A normal app with a Dock icon; the chat panel itself stays non-activating (see GlassWindow).
app.setActivationPolicy(.regular)
app.run()
