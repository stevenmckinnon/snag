import Foundation
import SnagCore

/// Scores the inspector against faults the owner really reported:
/// `Snag --scorecard cases.json [--out dir] [--taste file.md]`.
/// Makes two Claude Code calls per fault case, so a run of twenty costs a couple of dollars.
enum DevScorecard {
    /// `Snag --rulings` says what has been kept and what marking against it would cost. Free.
    /// `Snag --rulings --run [--taste file.md] [--model alias] [--out dir] [--reminded] [--house [file.md]]`
    /// runs it: one inspection a screen and one judge call a ruling. `--reminded` reminds each inspection
    /// of its job's dismissals, as a real one is; without it the rules are marked by themselves. `--house`
    /// gives each job's inspections the house rules saved on that job; with a file, that file's lines for
    /// every job, to try rules before saving them.
    static func runRulingsIfAsked(_ arguments: [String]) -> Bool {
        guard arguments.contains("--rulings") else { return false }
        func value(after name: String) -> String? {
            arguments.firstIndex(of: name).flatMap { arguments.count > $0 + 1 ? arguments[$0 + 1] : nil }
        }
        @Sendable func say(_ line: String) { FileHandle.standardError.write(Data("\(line)\n".utf8)) }
        let store = RulingStore()
        let kept = store.load()
        print("Rulings kept: \(RulingStore.tally(kept)).")
        RulingStore.kindLines(kept).forEach { print($0) }
        // Ones kept with a picture of the fixed screen can't be marked against.
        let (rulings, leftOut) = Scorecard.usable(kept)
        if let line = Scorecard.leftOutLine(leftOut) { print(line) }
        let calls = Scorecard.rulingCalls(rulings)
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
        var house: [String: String] = [:]
        if arguments.contains("--house") {
            if let file = value(after: "--house"), !file.hasPrefix("--") {
                guard let text = try? String(contentsOfFile: file, encoding: .utf8) else {
                    say("Couldn't read the house rules file at \(file).")
                    exit(1)
                }
                for job in Set(rulings.map(\.job)) { house[job] = text }
            } else {
                // Read without touching the file, as the MCP server does.
                let saved = (try? Data(contentsOf: JobStore().file)).flatMap { try? JSONDecoder().decode(JobBook.self, from: $0) }
                for job in saved?.jobs ?? [] {
                    if let rules = job.houseRules { house[job.displayName] = rules }
                }
                house = house.filter { name, _ in rulings.contains { $0.job == name } }
            }
            guard house.values.contains(where: { !HouseRules.lines($0).isEmpty }) else {
                say("No house rules to try: none are saved on the jobs these rulings are from. Write some in Snag, or pass a file after --house.")
                exit(1)
            }
            for (job, rules) in house.sorted(by: { $0.key < $1.key }) {
                say("House rules for \(job): \(HouseRules.lines(rules).count) lines.")
            }
        }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let run = await Scorecard.run(rulings: rulings, screens: store.screens, taste: taste, model: model, reminded: reminded, house: house) { screen in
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
