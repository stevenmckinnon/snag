import Foundation
import SnagCore

/// Scores the inspector against faults the owner really reported:
/// `Snag --scorecard cases.json [--out dir] [--taste file.md]`.
/// Makes two Claude Code calls per fault case, so a run of twenty costs a couple of dollars.
enum DevScorecard {
    /// `Snag --rulings` says what has been kept and what marking against it would cost. Free.
    /// `Snag --rulings --run [--taste file.md] [--model alias] [--out dir] [--reminded]` runs it: one
    /// inspection a screen and one judge call a ruling. `--reminded` reminds each inspection of its
    /// job's dismissals, as a real one is; without it the rules are marked by themselves.
    static func runRulingsIfAsked(_ arguments: [String]) -> Bool {
        guard arguments.contains("--rulings") else { return false }
        func value(after name: String) -> String? {
            arguments.firstIndex(of: name).flatMap { arguments.count > $0 + 1 ? arguments[$0 + 1] : nil }
        }
        @Sendable func say(_ line: String) { FileHandle.standardError.write(Data("\(line)\n".utf8)) }
        let store = RulingStore()
        let rulings = store.load()
        let calls = Scorecard.rulingCalls(rulings)
        print("Rulings kept: \(RulingStore.tally(rulings)).")
        guard !rulings.isEmpty else { return true }
        print("Marking against them takes \(calls.screens) \(calls.screens == 1 ? "inspection" : "inspections") and \(calls.judges) judge \(calls.judges == 1 ? "call" : "calls"): \(WebShot.costEstimate(screens: calls.screens + calls.judges)) at most.")
        guard arguments.contains("--run") else {
            print("Add --run to do it.")
            return true
        }
        var taste = Rubric.defaultTaste
        if let file = value(after: "--taste") {
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else {
                say("Couldn't read the taste file at \(file).")
                exit(1)
            }
            taste = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let out = value(after: "--out").map { URL(fileURLWithPath: $0) }
            ?? AppFolders.support.appendingPathComponent("scorecard/runs", isDirectory: true)
        let model = value(after: "--model")
        let reminded = arguments.contains("--reminded")
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let run = await Scorecard.run(rulings: rulings, screens: store.screens, taste: taste, model: model, reminded: reminded) { screen in
                say("\(screen.screen ?? screen.image): \(screen.error ?? "\(screen.rulings.filter { $0.raised == true }.count) of \(screen.rulings.count) raised")")
            }
            print(Scorecard.markdown(for: run))
            if let saved = try? Scorecard.save(run, to: out) {
                say(saved.report.path)
                say(saved.json.path)
            }
            done.signal()
        }
        done.wait()
        return true
    }

    static func runIfAsked(_ arguments: [String]) -> Bool {
        guard let flag = arguments.firstIndex(of: "--scorecard"), arguments.count > flag + 1 else { return false }
        func value(after name: String) -> String? {
            arguments.firstIndex(of: name).flatMap { arguments.count > $0 + 1 ? arguments[$0 + 1] : nil }
        }
        @Sendable func say(_ line: String) { FileHandle.standardError.write(Data("\(line)\n".utf8)) }

        let casesFile = URL(fileURLWithPath: arguments[flag + 1])
        let out = value(after: "--out").map { URL(fileURLWithPath: $0) }
            ?? AppFolders.support.appendingPathComponent("scorecard/runs", isDirectory: true)
        var taste = Rubric.defaultTaste
        if let file = value(after: "--taste") {
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else {
                say("Couldn't read the taste file at \(file).")
                exit(1)
            }
            taste = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                let run = try await Scorecard.run(casesFile: casesFile, taste: taste) { result in
                    say("\(result.id): \(result.error ?? Scorecard.outcome(result))")
                }
                print(Scorecard.markdown(for: run))
                let saved = try Scorecard.save(run, to: out)
                say(saved.report.path)
                say(saved.json.path)
            } catch {
                say("Scorecard failed: \(error.localizedDescription)")
                exit(1)
            }
            done.signal()
        }
        done.wait()
        return true
    }
}
