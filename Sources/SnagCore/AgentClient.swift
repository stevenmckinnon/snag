import Foundation

// How to add Snag's MCP server to each place people work with an agent. Every client wants the same two
// facts (the app's own executable, and `--mcp`) in a different shape: a command to run once, or a block for
// its settings file. The shapes were read from each client's documentation in December 2026, and the
// Claude Code, Gemini CLI and opencode commands were run against a scratch home folder.

/// A coding agent's app or command-line tool that can use an MCP server.
public enum AgentClient: String, CaseIterable, Identifiable, Sendable {
    case claudeCode, claudeDesktop, codex, cursor, vsCode, gemini, opencode, zed, other

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .claudeDesktop: "Claude Desktop"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .vsCode: "VS Code"
        case .gemini: "Gemini CLI"
        case .opencode: "opencode"
        case .zed: "Zed"
        case .other: "Another app"
        }
    }

    /// What the owner is given: a line for a terminal, or a block for a settings file.
    public enum Kind: Sendable { case command, config }

    public var kind: Kind {
        switch self {
        case .claudeCode, .codex, .vsCode, .gemini, .opencode: .command
        case .claudeDesktop, .cursor, .zed, .other: .config
        }
    }

    public var copyLabel: String { kind == .command ? "Copy command" : "Copy config" }

    /// The command or settings block that adds Snag, for a copy of Snag at `executable`.
    public func snippet(executable: String) -> String {
        let quoted = Self.quoted(executable)
        switch self {
        case .claudeCode:
            return "claude mcp add --scope user snag -- \(quoted) --mcp"
        case .codex:
            return "codex mcp add snag -- \(quoted) --mcp"
        case .gemini:
            return "gemini mcp add --scope user snag \(quoted) --mcp"
        case .opencode:
            return "opencode mcp add snag --global -- \(quoted) --mcp"
        case .vsCode:
            let entry: [String: Any] = ["name": "snag", "type": "stdio", "command": executable, "args": ["--mcp"]]
            return "code --add-mcp '\(Self.json(entry, pretty: false).replacingOccurrences(of: "'", with: "'\\''"))'"
        case .claudeDesktop, .other:
            return Self.json(["mcpServers": ["snag": ["command": executable, "args": ["--mcp"]]]])
        case .cursor:
            return Self.json(["mcpServers": ["snag": ["type": "stdio", "command": executable, "args": ["--mcp"]]]])
        case .zed:
            return Self.json(["context_servers": ["snag": ["command": executable, "args": ["--mcp"], "env": [String: String]()]]])
        }
    }

    /// Where the snippet goes and what it does, in a sentence or two.
    public var steps: String {
        switch self {
        case .claudeCode:
            "Run it once in any terminal. It adds Snag for Claude Code in every project on this Mac."
        case .codex:
            "Run it once in any terminal. Codex's command line, app and editor extension share the one list of servers."
        case .gemini:
            "Run it once in any terminal. It adds Snag to your own Gemini settings, so it's there in every project."
        case .opencode:
            "Run it once in any terminal. It adds Snag to opencode's global settings, so it's there in every project."
        case .vsCode:
            "Run it once in any terminal. It adds Snag to your VS Code profile, for Copilot's agent mode."
        case .claudeDesktop:
            "In the menu bar choose Claude › Settings…, then Developer, then Edit Config. Put this in the file, then quit Claude and open it again. If the file already lists servers, add \"snag\" beside them."
        case .cursor:
            "Put this in ~/.cursor/mcp.json (make the file if it isn't there) for every project. If the file already lists servers, add \"snag\" beside them."
        case .zed:
            "In Zed run \"zed: open settings file\" and add this to it. If the file already has context_servers, add \"snag\" beside them."
        case .other:
            "For an app with its own MCP settings: paste this where it lists its servers."
        }
    }

    /// A path inside double quotes for a shell, so a space or a dollar sign in it stays part of the path.
    static func quoted(_ path: String) -> String {
        var escaped = ""
        for character in path {
            if "\\\"$`".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return "\"\(escaped)\""
    }

    static func json(_ object: [String: Any], pretty: Bool = true) -> String {
        var options: JSONSerialization.WritingOptions = [.withoutEscapingSlashes, .sortedKeys]
        if pretty { options.insert(.prettyPrinted) }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: options)) ?? Data()
        // An empty object is written across three lines; one is plenty.
        return String(decoding: data, as: UTF8.self).replacingOccurrences(of: #"\{\s+\}"#, with: "{}", options: .regularExpression)
    }
}
