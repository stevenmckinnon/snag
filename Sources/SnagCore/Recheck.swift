import Foundation

/// A second look at a screen after someone has been fixing: which of its open snags are still there?
public enum Recheck {
    public struct Answer: Decodable, Equatable, Sendable {
        /// False when the new screenshot is plainly a different screen, so nothing should be ticked off.
        public var sameScreen: Bool
        /// Numbers (from 1) of the listed snags that are still visible.
        public var stillThere: [Int]

        public init(sameScreen: Bool, stillThere: [Int]) {
            self.sameScreen = sameScreen; self.stillThere = stillThere
        }
    }

    public static let schema = """
    {"type":"object","properties":{"sameScreen":{"type":"boolean"},"stillThere":{"type":"array","items":{"type":"integer"}}},"required":["sameScreen","stillThere"]}
    """

    public static func prompt(imagePath: String, screen: String?, snags: [Snag]) -> String {
        let list = snags.enumerated().map { "\($0.offset + 1). \($0.element.title): \($0.element.detail)" }.joined(separator: "\n")
        return """
        You are a snagging inspector checking whether faults have been fixed.

        Read the screenshot at \(imagePath). It should be a new capture of this screen: \(screen ?? "unknown").

        These snags were open on the earlier capture:
        \(list)

        - `sameScreen`: false if this is plainly a different screen from the one described. Then return an empty `stillThere`.
        - `stillThere`: the numbers of the snags that are still visible. Leave a number out only if you can see it has been fixed. If you can't tell, it is still there.
        - One exception: a snag that was only about something being cut by the top or bottom edge of the image, or about a list or carousel running off a side, was the edge of the capture and never a fault. Leave its number out. A single title, label, button or control cut off at a side edge is still a fault.
        """
    }

    public static func ask(imagePath: String, screen: String?, snags: [Snag], model: String? = nil, job: String? = nil) async throws -> Answer {
        let data = try await ClaudeCLI.runAbout(
            imagePath: imagePath, job: job, prompt: prompt(imagePath: imagePath, screen: screen, snags: snags), schema: schema,
            model: model, name: ClaudeCLI.sessionName("looking again at", imagePath: imagePath))
        return try ClaudeCLI.decode(data, as: Answer.self)
    }
}

public extension Room {
    /// Tick off the open snags the re-check no longer sees. Returns how many were ticked.
    /// `asked` is the list that was sent, in the order it was numbered.
    mutating func apply(_ answer: Recheck.Answer, asked: [Snag.ID]) -> Int {
        guard answer.sameScreen else { return 0 }
        let still = Set(answer.stillThere)
        var ticked = 0
        for (offset, id) in asked.enumerated() where !still.contains(offset + 1) {
            if let index = snags.firstIndex(where: { $0.id == id && $0.status == .open }) {
                snags[index].status = .fixed
                ticked += 1
            }
        }
        return ticked
    }
}

public extension Room {
    /// After a look again: an agent's "fixed" on a snag that is still open no longer stands. Returns how many.
    mutating func withdrawClaims(among asked: [Snag.ID]) -> Int {
        var withdrawn = 0
        for index in snags.indices where asked.contains(snags[index].id) && snags[index].isClaimed {
            snags[index].claim = nil
            withdrawn += 1
        }
        return withdrawn
    }
}

public extension Room {
    /// Whether a re-check answer still fits this room: it's still inspected and still holds every snag that
    /// was asked about. Not if it was inspected afresh (Try again) while the re-check was out.
    func stillMatches(asked: [Snag.ID]) -> Bool {
        state == .done && asked.allSatisfy { id in snags.contains { $0.id == id } }
    }
}

public extension Recheck {
    static let captureMarker = " – recheck "

    /// Where a fresh capture of a watched screen goes: next to the old one, named after the original
    /// capture, so looking again twice doesn't give "x – recheck 1 – recheck 2".
    static func capturePath(replacing oldPath: String, stamp: Int) -> String {
        let old = URL(fileURLWithPath: oldPath)
        var base = old.deletingPathExtension().lastPathComponent
        if let marker = base.range(of: captureMarker, options: .backwards) { base = String(base[..<marker.lowerBound]) }
        return old.deletingLastPathComponent().appendingPathComponent("\(base)\(captureMarker)\(stamp).png").path
    }

    /// A capture Snag made itself for an earlier re-check, inside its own captures folder: safe to delete
    /// once a newer one replaces it. Screenshots the owner gave, and the original capture, are kept.
    static func isOwnRecapture(_ path: String, capturesFolder: URL = AppFolders.captures) -> Bool {
        let file = URL(fileURLWithPath: path).standardizedFileURL
        let folder = capturesFolder.standardizedFileURL.path + "/"
        return file.path.hasPrefix(folder)
            && file.deletingPathExtension().lastPathComponent.contains(captureMarker)
            && file.pathExtension.lowercased() == "png"
    }
}

/// A time limit on a Claude Code call. A call that never answers would otherwise leave its screen on
/// "Looking…" for good and hold one of the three places, and three of them would stop the walk-round.
public enum TimeLimit {
    public struct Expired: Error, LocalizedError, Equatable {
        public var seconds: Double
        public var errorDescription: String? {
            let whole = Int(seconds.rounded())
            let span = whole >= 60 && whole % 60 == 0
                ? "\(whole / 60) minute\(whole == 60 ? "" : "s")"
                : "\(whole) second\(whole == 1 ? "" : "s")"
            return "No answer from Claude Code after \(span), so he stopped waiting. Try again."
        }
    }

    /// Runs `operation`, giving up after `seconds`. On giving up (or if the caller is cancelled) the
    /// operation is cancelled, which stops the Claude Code process, and this returns at once without
    /// waiting for it to wind down.
    public static func run<T>(seconds: Double, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let gate = Gate<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                gate.wait(continuation)
                gate.work = Task { do { gate.finish(.success(try await operation())) } catch { gate.finish(.failure(error)) } }
                gate.timer = Task {
                    try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
                    if !Task.isCancelled { gate.finish(.failure(Expired(seconds: seconds))) }
                }
            }
        } onCancel: {
            gate.finish(.failure(CancellationError()))
        }
    }

    /// Whichever finishes first (the work, the timer, or cancellation) settles the answer; the others are stopped.
    private final class Gate<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        private var early: Result<T, Error>?
        private var settled = false
        private var _work: Task<Void, Never>?
        private var _timer: Task<Void, Never>?

        var work: Task<Void, Never>? {
            get { lock.withLock { _work } }
            set { lock.lock(); _work = newValue; let late = settled; lock.unlock(); if late { newValue?.cancel() } }
        }
        var timer: Task<Void, Never>? {
            get { lock.withLock { _timer } }
            set { lock.lock(); _timer = newValue; let late = settled; lock.unlock(); if late { newValue?.cancel() } }
        }

        func wait(_ continuation: CheckedContinuation<T, Error>) {
            lock.lock()
            if let early {
                lock.unlock()
                continuation.resume(with: early)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }

        func finish(_ result: Result<T, Error>) {
            lock.lock()
            guard !settled else { lock.unlock(); return }
            settled = true
            let waiting = continuation
            continuation = nil
            if waiting == nil { early = result }
            let work = _work, timer = _timer
            lock.unlock()
            timer?.cancel()
            if case .failure = result { work?.cancel() }
            waiting?.resume(with: result)
        }
    }
}

/// What to tell the owner when a Claude Code call fails, in plain words.
public struct CallProblem: Equatable, Sendable {
    public var message: String
    /// Every other call would fail the same way (not installed, signed out, out of usage), so don't make them.
    public var stopsTheRest: Bool

    public init(message: String, stopsTheRest: Bool) {
        self.message = message; self.stopsTheRest = stopsTheRest
    }

    /// Nil for a cancelled call: that's not a failure to report.
    public init?(_ error: Error) {
        if error is CancellationError { return nil }
        switch error {
        case ClaudeCLI.Failure.notInstalled:
            self.init(message: ClaudeCLI.Failure.notInstalled.localizedDescription, stopsTheRest: true)
        case ClaudeCLI.Failure.unreadableReply:
            self.init(message: "Claude replied, but not with an answer he could use. Try again.", stopsTheRest: false)
        case ClaudeCLI.Failure.failed(let said):
            let lower = said.lowercased()
            let signedOut = ["log in", "login", "logged in", "sign in", "signed in", "api key", "authenticat", "oauth", "unauthorized", "401"]
            let outOfUsage = ["usage limit", "rate limit", "limit reached", "credit balance", "quota"]
            let quote = said.count > 160 ? String(said.prefix(160)) + "…" : said
            if signedOut.contains(where: lower.contains) {
                self.init(message: "Claude Code isn't signed in. Run claude in Terminal and sign in, then press Try again. (It said: \(quote))", stopsTheRest: true)
            } else if outOfUsage.contains(where: lower.contains) {
                self.init(message: "Claude Code says you've reached a usage limit. Try again later. (It said: \(quote))", stopsTheRest: true)
            } else {
                let ending = quote.hasSuffix(".") || quote.hasSuffix("…") ? " " : ". "
                self.init(message: quote + ending + "Try again.", stopsTheRest: false)
            }
        default:
            self.init(message: error.localizedDescription, stopsTheRest: false)
        }
    }
}
