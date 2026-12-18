import Foundation

/// Runs Claude Code headless, on the owner's own account, to look at one screenshot.
///
///   claude -p --output-format json
///     --tools Read --allowedTools Read     # it can read the image and nothing else: no Bash, Edit, Web
///     --permission-mode dontAsk            # anything else is refused, never asked about
///     --setting-sources ""                 # ignore user and project settings, hooks and plugins
///     --strict-mcp-config                  # no MCP servers
///     --no-session-persistence             # inspections don't pile up in the owner's session history
///     --max-turns 4 --max-budget-usd 0.5   # one screenshot can't run away
///     --json-schema <schema>               # the reply is the snag list, as JSON
///
/// The prompt goes on stdin. The working directory is the image's own folder, so Read reaches it.
/// The scorecard's judge uses the same flags with `--tools ""`: it reads words, not files, so it gets no tools.
/// Checked against Claude Code 2.1.337.
public enum ClaudeCLI {
    public enum Failure: Error, LocalizedError, Equatable {
        case notInstalled
        case failed(String)
        case unreadableReply

        public var errorDescription: String? {
            switch self {
            case .notInstalled: return "Claude Code isn't installed. Install it, run `claude` once to sign in, then try again."
            case .failed(let why): return why
            case .unreadableReply: return "Claude replied, but not with a snag list."
            }
        }
    }

    public struct Reply: Decodable, Equatable {
        public struct Found: Decodable, Equatable {
            public var title: String
            public var detail: String
            public var severity: Severity
            public var box: Box
            /// Only asked for when the owner's list has named lines (`Rubric.kinds`).
            public var kind: String?
        }
        public var screen: String
        public var snags: [Found]
    }

    /// Claude Code's own wrapper round the reply. `Answer` is whatever the schema asked for.
    struct Envelope<Answer: Decodable>: Decodable {
        var is_error: Bool?
        var result: String?
        var structured_output: Answer?
    }

    /// `tools` is everything Claude may use. The inspector gets Read; an empty list means no tools at all.
    /// `name` is what the call is listed as wherever running Claude Code sessions are shown (Dashbar,
    /// `claude agents`). It changes nothing about what the call may do.
    public static func arguments(schema: String, tools: [String] = ["Read"], model: String? = nil, name: String? = nil, alsoReadable: [URL] = []) -> [String] {
        var args = ["-p", "--output-format", "json", "--tools", tools.joined(separator: ",")]
        if !tools.isEmpty { args += ["--allowedTools", tools.joined(separator: ",")] }
        args += [
            "--permission-mode", "dontAsk",
            "--setting-sources", "",
            "--strict-mcp-config",
            "--no-session-persistence",
            "--max-turns", "4", "--max-budget-usd", "0.5",
            "--json-schema", schema,
        ]
        if let model, !model.isEmpty { args += ["--model", model] }
        if let name, !name.isEmpty { args += ["--name", name] }
        // The screenshot's own folder, when the call runs somewhere else (see `workFolder`).
        for folder in alsoReadable { args += ["--add-dir", folder.path] }
        return args
    }

    /// For a test launch: `SNAG_CLAUDE=<path>` is used in place of the real Claude Code, and nowhere
    /// else is looked. A path with nothing at it stands for "not installed".
    public static let overrideVariable = "SNAG_CLAUDE"

    /// A Mac app doesn't get the shell's PATH, so look where Claude Code installs itself, then at
    /// wherever the owner's own shell found it (`searchShell`).
    public static func locate(home: String = NSHomeDirectory(), environment: [String: String] = ProcessInfo.processInfo.environment,
                              fileExists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        if let named = environment[overrideVariable], !named.isEmpty { return fileExists(named) ? named : nil }
        let places = [
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(home)/.npm-global/bin/claude",
            "\(home)/.bun/bin/claude",
        ]
        if let found = places.first(where: fileExists) { return found }
        if let found = shellFound.value, fileExists(found) { return found }
        return nil
    }

    /// Where the owner's login shell last said `claude` is, if it was asked and had an answer.
    private static let shellFound = Kept<String>()

    /// Asks the owner's own shell where `claude` is, for installs outside the usual folders (a Node
    /// version manager's, a custom prefix). Only worth calling when `locate` finds nothing. The
    /// answer is remembered for `locate`. Nothing is asked in a test launch that names its own.
    @discardableResult
    public static func searchShell(environment: [String: String] = ProcessInfo.processInfo.environment, timeLimit: Double = 8) async -> String? {
        guard environment[overrideVariable] == nil else { return nil }
        let shell = environment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
        guard FileManager.default.isExecutableFile(atPath: shell) else { return nil }
        // A login, interactive shell, so the lines in the owner's profile that set PATH are read.
        let ran = try? await TimeLimit.run(seconds: timeLimit) {
            try await launch(executable: URL(fileURLWithPath: shell), arguments: ["-l", "-i", "-c", "command -v claude"],
                             input: Data(), workingDirectory: FileManager.default.temporaryDirectory)
        }
        guard let ran, let found = FirstRun.claudePath(inShellOutput: String(decoding: ran.output, as: UTF8.self),
                                                      isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        shellFound.value = found
        return found
    }

    /// One value behind a lock.
    private final class Kept<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value?
        var value: Value? {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
    }

    /// Whether Claude Code is signed in, as far as it will say without making a paid call.
    public enum SignIn: Equatable, Sendable {
        case signedIn
        case signedOut
        /// It didn't answer in a way we can read (an older Claude Code, a timeout). Say nothing.
        case unknown
    }

    public static let signedOutMessage = "Claude Code is installed but not signed in, so he can't inspect anything yet. Open Terminal, run `claude auth login`, then come back here."

    /// Reads the answer to `claude auth status --json`. Only the signed-in flag is looked at.
    public static func signIn(from output: Data) -> SignIn {
        struct Status: Decodable { var loggedIn: Bool? }
        guard let status = try? JSONDecoder().decode(Status.self, from: output), let loggedIn = status.loggedIn else { return .unknown }
        return loggedIn ? .signedIn : .signedOut
    }

    /// Asks Claude Code whether it's signed in. Free and quick; `.unknown` if it can't be asked.
    public static func signInStatus(executable: String? = locate(), timeLimit: Double = 10) async -> SignIn {
        guard let executable else { return .unknown }
        do {
            let ran = try await TimeLimit.run(seconds: timeLimit) {
                try await launch(executable: URL(fileURLWithPath: executable), arguments: ["auth", "status", "--json"],
                                 input: Data(), workingDirectory: FileManager.default.temporaryDirectory)
            }
            return signIn(from: ran.output)
        } catch {
            return .unknown
        }
    }

    public static func parse(_ data: Data) throws -> Reply {
        try decode(data, as: Reply.self)
    }

    /// Pull the structured answer out of Claude Code's reply.
    public static func decode<Answer: Decodable>(_ data: Data, as type: Answer.Type) throws -> Answer {
        guard let envelope = try? JSONDecoder().decode(Envelope<Answer>.self, from: data) else { throw Failure.unreadableReply }
        if envelope.is_error == true { throw Failure.failed(envelope.result ?? "Claude Code reported an error.") }
        guard let answer = envelope.structured_output else { throw Failure.unreadableReply }
        return answer
    }

    /// "Snag: inspecting Bin Man – 1" for a screenshot at this path. Without a name a call is listed
    /// under its folder, which for a capture is only a date.
    public static func sessionName(_ doing: String, imagePath: String) -> String {
        let label = URL(fileURLWithPath: imagePath).deletingPathExtension().lastPathComponent
        let short = label.count > 60 ? String(label.prefix(60)) + "…" : label
        return "Snag: \(doing) \(short)"
    }

    /// Where a call about one of this job's screens runs: an empty folder named after the job. Session
    /// lists (Dashbar, `claude agents`) head a call with its folder's name, and a capture's own folder
    /// is only a date. The screenshot's folder is added to what the call may read.
    public static func workFolder(job: String?, in support: URL = AppFolders.support) -> URL {
        let cleaned = (job ?? "").components(separatedBy: CharacterSet(charactersIn: "/:\\\n\r\t")).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        let name = cleaned.isEmpty ? "Snag" : String(cleaned.prefix(60))
        return support.appendingPathComponent("work", isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }

    /// One call about a screenshot, run in the job's work folder with the screenshot's folder readable.
    public static func runAbout(imagePath: String, job: String?, prompt: String, schema: String, model: String?, name: String) async throws -> Data {
        let imageFolder = URL(fileURLWithPath: imagePath).deletingLastPathComponent()
        let work = workFolder(job: job)
        // If the work folder can't be made, run beside the screenshot as before.
        let made = (try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)) != nil
        return try await run(prompt: prompt, schema: schema, tools: ["Read"], workingDirectory: made ? work : imageFolder,
                             model: model, name: name, alsoReadable: made ? [imageFolder] : [])
    }

    public static func inspect(imagePath: String, rubric: Rubric, model: String? = nil, job: String? = nil) async throws -> Reply {
        let data = try await runAbout(imagePath: imagePath, job: job, prompt: rubric.prompt(imagePath: imagePath), schema: rubric.schema,
                                      model: model, name: sessionName("inspecting", imagePath: imagePath))
        return try parse(data)
    }

    /// One headless Claude Code call. Returns its JSON reply, already checked for errors; read it with `decode`.
    public static func run(prompt: String, schema: String, tools: [String], workingDirectory: URL, model: String? = nil, name: String? = nil, alsoReadable: [URL] = []) async throws -> Data {
        // Cancelled before anything happened: don't even look for Claude Code.
        try Task.checkCancellation()
        guard let binary = locate() else { throw Failure.notInstalled }
        let ran = try await launch(executable: URL(fileURLWithPath: binary), arguments: arguments(schema: schema, tools: tools, model: model, name: name, alsoReadable: alsoReadable),
                                   input: Data(prompt.utf8), workingDirectory: workingDirectory)
        do {
            // Only checking it is a healthy reply here; the caller knows what shape the answer is.
            _ = try decode(ran.output, as: Anything.self)
            return ran.output
        } catch Failure.unreadableReply where ran.status != 0 {
            let said = String(data: ran.errors, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw Failure.failed(said.isEmpty ? "Claude Code stopped (exit \(ran.status))." : String(said.prefix(300)))
        }
    }

    /// What a finished process wrote, and how it ended.
    struct Ran {
        var output: Data
        var errors: Data
        var status: Int32
    }

    /// Runs one process to the end with `input` on its stdin. A call cancelled before the process
    /// starts never starts it (each Claude Code call costs the owner money); one cancelled while it
    /// runs is stopped. Either way it throws `CancellationError`.
    static func launch(executable: URL, arguments: [String], input: Data, workingDirectory: URL) async throws -> Ran {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory

        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        // A process stopped before it reads its stdin must not take Snag down with SIGPIPE.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let launch = Launch(process)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Ran, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        // Cancelled before it started: don't start a call nobody is waiting for.
                        guard try launch.start() else { continuation.resume(throwing: CancellationError()); return }
                    } catch {
                        continuation.resume(throwing: Failure.failed("Couldn't start Claude Code: \(error.localizedDescription)"))
                        return
                    }
                    try? stdin.fileHandleForWriting.write(contentsOf: input)
                    try? stdin.fileHandleForWriting.close()
                    // Drain both pipes before waiting, or a long reply fills the pipe and the process never exits.
                    var errData = Data()
                    let errQueue = DispatchQueue(label: "snag.claude.stderr")
                    let group = DispatchGroup()
                    group.enter()
                    errQueue.async {
                        errData = stderr.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    let outData = stdout.fileHandleForReading.readDataToEndOfFile()
                    group.wait()
                    process.waitUntilExit()
                    if launch.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(returning: Ran(output: outData, errors: errData, status: process.terminationStatus))
                    }
                }
            }
        } onCancel: {
            launch.cancel()
        }
    }

    /// The start-or-not decision, shared by the cancellation handler and the queue that starts the
    /// process. One lock covers both, so a cancel lands either before the start (it never happens)
    /// or after it (the process is stopped), never in between.
    private final class Launch: @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private var cancelled = false

        init(_ process: Process) { self.process = process }

        var isCancelled: Bool { lock.withLock { cancelled } }

        /// Starts the process, unless the call was cancelled first. False when it wasn't started.
        func start() throws -> Bool {
            try lock.withLock {
                guard !cancelled else { return false }
                try process.run()
                return true
            }
        }

        func cancel() {
            lock.withLock {
                cancelled = true
                if process.isRunning { process.terminate() }
            }
        }
    }

    /// Decodes from any JSON value. Used to check a reply has an answer without caring what it is.
    private struct Anything: Decodable {
        init(from decoder: Decoder) throws {}
    }
}

public extension Room {
    /// Fold the inspector's reply into this room.
    mutating func take(_ reply: ClaudeCLI.Reply) {
        screen = reply.screen
        snags = reply.snags.prefix(Rubric.maxSnagsPerRoom).map {
            let kind = $0.kind?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Snag(title: $0.title, detail: $0.detail, severity: $0.severity, box: $0.box.clamped, kind: kind.isEmpty ? nil : kind)
        }
        state = .done
    }
}
