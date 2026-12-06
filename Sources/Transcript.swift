import Foundation

/// The `claude` tool saves every session, pictures included, as
/// `~/.claude/projects/<working folder, encoded>/<session id>.jsonl`. Jarvis removes the files of a
/// chat when that chat ends, and never touches anything else.
enum Transcript {
    /// The folder name the CLI uses for a working folder: every character that is not an ASCII
    /// letter or digit (counted in UTF-16 units, like JavaScript) becomes "-". Longer names than 200
    /// get a hash suffix in the CLI; those are not reproduced here, so nil.
    static func folderName(for workDirectory: String) -> String? {
        let path = workDirectory.precomposedStringWithCanonicalMapping
        let name = String(path.utf16.map { unit -> Character in
            switch unit {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return Character(Unicode.Scalar(unit)!)
            default: return "-"
            }
        })
        return name.isEmpty || name.count > 200 ? nil : name
    }

    /// The transcript file of `sessionID`, or nil unless the id is a plain UUID and the file
    /// lies directly inside the project folder of `workDirectory`.
    static func url(sessionID: String, workDirectory: URL, home: String) -> URL? {
        guard sessionID.count == 36, UUID(uuidString: sessionID) != nil,
            sessionID.range(of: "^[0-9a-fA-F-]{36}$", options: .regularExpression) != nil,
            let name = folderName(for: workDirectory.resolvingSymlinksInPath().path)
        else { return nil }
        let folder = URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        let file = folder.appendingPathComponent("\(sessionID).jsonl", isDirectory: false)
        let parent = file.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path
        guard parent == folder.resolvingSymlinksInPath().standardizedFileURL.path else { return nil }
        return file
    }

    /// Deletes the transcripts of these sessions; errors are ignored.
    static func remove(sessionIDs: Set<String>, workDirectory: URL, home: String = NSHomeDirectory()) {
        for id in sessionIDs {
            guard let file = url(sessionID: id, workDirectory: workDirectory, home: home) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Waits (up to a few seconds, then kills it) until `process` has exited, so the CLI cannot
    /// write the file again after it is gone.
    static func waitForExit(_ process: Process?) {
        guard let process, process.isRunning else { return }
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning && Date() < deadline { usleep(50_000) }
        guard process.isRunning else { return }
        kill(process.processIdentifier, SIGKILL)
        let hardDeadline = Date().addingTimeInterval(1)
        while process.isRunning && Date() < hardDeadline { usleep(20_000) }
    }
}
