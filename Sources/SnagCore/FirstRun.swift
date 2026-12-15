import Foundation

/// What stands between a new owner and a first inspection: Claude Code missing or signed out, and
/// knowing what an inspection costs before the first one is paid for.
public enum FirstRun {
    public enum Setup: Equatable, Sendable {
        case ready
        /// Claude Code isn't anywhere he looks.
        case noClaudeCode
        /// It's installed and says it isn't signed in.
        case signedOut
    }

    public static func setup(claudeFound: Bool, signedOut: Bool) -> Setup {
        if !claudeFound { return .noClaudeCode }
        return signedOut ? .signedOut : .ready
    }

    /// Anthropic's own installer, as its setup guide gives it.
    public static let installCommand = "curl -fsSL https://claude.ai/install.sh | bash"
    public static let installGuide = "https://code.claude.com/docs/en/setup"

    /// What a card says: a heading and a couple of plain sentences under it.
    public struct Card: Equatable, Sendable {
        public var title: String
        public var body: String
    }

    public static func card(for setup: Setup) -> Card? {
        switch setup {
        case .ready:
            return nil
        case .noClaudeCode:
            return Card(title: "He needs Claude Code to inspect your screens",
                        body: "Snag looks at each screen through Claude Code, on your own Claude account. Install it, sign in, and come back: he notices by himself. His sample screen works without it.")
        case .signedOut:
            return Card(title: "Claude Code isn't signed in",
                        body: "It's installed, but it has to be signed in to your Claude account before he can inspect anything. Sign in once in Terminal and come back: he notices by himself.")
        }
    }

    /// What the owner is told before the first inspection they pay for.
    public static func goAhead(screens: Int, limit: Int) -> Card {
        let these = screens == 1 ? "this screen" : "these \(screens) screens"
        return Card(title: "Before he looks: what an inspection costs",
                    body: "Each screen is one Claude Code request, paid from your Claude account: about \(WebShot.centsPerScreen) cents a screen on the default model, so \(WebShot.costEstimate(screens: screens)) for \(these). Nothing has been sent yet. He takes on at most \(limit) new screens at a time. Change that, or the model, in Settings.")
    }

    /// The card's other button: nothing is sent, and the screens wait, held, until the owner says go.
    public static let notNow = "Not now"

    public static func goAheadButton(screens: Int) -> String {
        screens == 1 ? "Inspect this screen" : "Inspect \(screens) screens"
    }

    /// Why an agent can't have him inspect yet, or nil when it can. An agent mustn't spend the
    /// owner's money before the owner has seen what an inspection costs.
    public static func agentRefusal(setup: Setup, costAgreed: Bool) -> String? {
        switch setup {
        case .noClaudeCode:
            return "Snag can't inspect yet: Claude Code isn't installed where Snag can find it. The owner has to open Snag and follow the setup card there."
        case .signedOut:
            return "Snag can't inspect yet: Claude Code isn't signed in. The owner has to open Snag and sign in from the setup card there."
        case .ready:
            return costAgreed ? nil : "Snag hasn't inspected anything for its owner yet, so it won't start at an agent's request: each screen is a paid call on the owner's account. Ask the owner to open Snag, add one screen and agree to the cost there. After that you can ask again."
        }
    }

    /// A script that signs Claude Code in, to open in Terminal.
    public static func signInScript(claude: String) -> String {
        let quoted = "'" + claude.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return """
        #!/bin/zsh
        # Opened by Snag: signs Claude Code in to your Claude account.
        clear
        echo "Signing Claude Code in. When it says you're signed in, go back to Snag."
        echo
        \(quoted) auth login
        echo
        echo "Done. You can close this window and go back to Snag."

        """
    }

    /// The path a login shell gives for `claude`, out of everything that shell printed while starting.
    public static func claudePath(inShellOutput output: String, isExecutable: (String) -> Bool) -> String? {
        output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { $0.hasPrefix("/") && $0.hasSuffix("/claude") && isExecutable($0) }
    }
}
