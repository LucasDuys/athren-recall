import AppKit
import SwiftUI

// Pressing Return for the user. Off until he switches it on for a destination.
// Only after a verified insert into a draft Recall saw him write, after a visible
// countdown that any key cancels, and only if field, text and caret are unchanged.
enum AutoSend {
    static let seconds = 3
    static let choices: [(key: String, name: String)] = [
        ("terminal:claude", "Claude Code in a terminal"), ("terminal:codex", "Codex CLI in a terminal"),
        ("com.openai.codex", "Codex"), ("com.openai.chat", "ChatGPT"), ("com.anthropic.claudefordesktop", "Claude"),
        ("com.anysphere.sand", "Grok Bot"), ("com.todesktop.230313mzl4w4u92", "Cursor"),
    ]
    // `prompt`: what would be sent. Never a prompt holding text Recall typed for him (a reply draft).
    static func allowed(_ prefs: Preferences, key: String?, seen: Bool, prompt: String = "") -> Bool {
        guard let key, seen, !prefs.paused, prefs.assist, !Authored.inside(prompt) else { return false }
        return prefs.auto_send.contains(key)
    }
    // What must still be there before Return: the same document, text and caret.
    static func state(document: String, text: String, caret: CFRange?) -> String {
        [document, text, caret.map { "\($0.location),\($0.length)" } ?? "-"].joined(separator: "\u{0}")
    }
    // The countdown. Returns true only if it ran to the end without being cancelled.
    static func countdown(from seconds: Int, step: Duration = .seconds(1), tick: (Int) -> Void) async -> Bool {
        for left in stride(from: seconds, to: 0, by: -1) {
            tick(left)
            do { try await Task.sleep(for: step) } catch { return false }
        }
        return !Task.isCancelled
    }
}
