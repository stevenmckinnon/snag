import Foundation

/// Takes a screenshot of every simulator that's running, whatever is on its screen.
public enum SimulatorCapture {
    public struct Device: Equatable, Sendable {
        public var udid: String
        public var name: String
    }

    public enum Failure: Error, LocalizedError {
        case noXcode
        case nothingBooted
        case noScreenshots

        public var errorDescription: String? {
            switch self {
            case .noScreenshots: return "The simulators are running, but none of them gave a screenshot. Try again, or restart the simulator."
            case .noXcode: return "Couldn't run Xcode's simulator tools. Is Xcode installed?"
            case .nothingBooted: return "No simulators are running. Start one with your app on screen, then try again."
            }
        }
    }

    /// `xcrun simctl list devices booted -j` → the devices in it.
    public static func parseBooted(_ data: Data) -> [Device] {
        struct Listing: Decodable {
            struct Entry: Decodable { var udid: String; var name: String; var state: String? }
            var devices: [String: [Entry]]
        }
        guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else { return [] }
        return listing.devices.values.flatMap { $0 }
            .filter { ($0.state ?? "Booted") == "Booted" }
            .map { Device(udid: $0.udid, name: $0.name) }
            .sorted { $0.name < $1.name }
    }

    /// The simulators that are running.
    public static func booted() throws -> [Device] {
        let listing = try run(["simctl", "list", "devices", "booted", "-j"])
        let devices = parseBooted(listing)
        guard !devices.isEmpty else { throw Failure.nothingBooted }
        return devices
    }

    /// The simulators running, for choosing among: none when none are (or Xcode's tools can't be run),
    /// so the caller can say so plainly. A simulator that doesn't answer in time is said as that, not
    /// as "none running". `list` is for tests.
    public static func running(_ list: () throws -> [Device] = booted) throws -> [Device] {
        do {
            return try list()
        } catch let stuck as Tool.TimedOut {
            throw stuck
        } catch {
            return []
        }
    }

    /// A new folder for one round of captures, named by the time.
    public static func newFolder(in folder: URL = AppFolders.captures) throws -> URL {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        var target = folder.appendingPathComponent(stamp, isDirectory: true)
        var number = 1
        while FileManager.default.fileExists(atPath: target.path) {
            number += 1
            target = folder.appendingPathComponent("\(stamp) \(number)", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }

    /// One simulator's screen, as it is now, written to `file`. Throws `noScreenshots` if it gave
    /// nothing, and a plain error if it didn't answer in time.
    public static func capture(_ device: Device, to file: URL) throws {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try run(["simctl", "io", device.udid, "screenshot", file.path])
        } catch let stuck as Tool.TimedOut {
            throw stuck
        } catch {
            throw Failure.noScreenshots
        }
        guard FileManager.default.fileExists(atPath: file.path) else { throw Failure.noScreenshots }
    }

    /// Those of `devices` that gave a screenshot, each with its file, in a new folder.
    public static func capture(_ devices: [Device], into folder: URL = AppFolders.captures) throws -> [(device: Device, file: URL)] {
        let target = try newFolder(in: folder)
        var shots: [(device: Device, file: URL)] = []
        var stuck: Error?
        for (device, name) in zip(devices, fileNames(for: devices)) {
            let file = target.appendingPathComponent(name)
            do {
                try capture(device, to: file)
                shots.append((device, file))
            } catch let late as Tool.TimedOut {
                stuck = late
            } catch {}
        }
        guard !shots.isEmpty else { throw stuck ?? Failure.noScreenshots }
        return shots
    }

    public static func captureBooted(into folder: URL = AppFolders.captures) throws -> [URL] {
        try capture(booted(), into: folder).map(\.file)
    }

    /// One file name per device: no slashes or colons, and two simulators with the same name (on
    /// different OS versions) don't overwrite each other.
    public static func fileNames(for devices: [Device]) -> [String] {
        var used: Set<String> = []
        return devices.map { device in
            var base = device.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: .whitespaces)
            if base.isEmpty || base.hasPrefix(".") { base = "Simulator" + base }
            var name = "\(base).png", number = 1
            while used.contains(name.lowercased()) {
                number += 1
                name = "\(base) \(number).png"
            }
            used.insert(name.lowercased())
            return name
        }
    }

    /// The longest one `simctl` call may take. A wedged simulator otherwise holds up every request
    /// queued behind it.
    public static let timeLimit: TimeInterval = 20

    @discardableResult
    static func run(_ arguments: [String]) throws -> Data {
        do {
            return try Tool.run(URL(fileURLWithPath: "/usr/bin/xcrun"), arguments, timeLimit: timeLimit)
        } catch let stuck as Tool.TimedOut {
            throw stuck
        } catch {
            throw Failure.noXcode
        }
    }

    /// Runs a command-line tool and gives back what it printed. Both of its outputs are read as it runs,
    /// so a chatty one can't fill a pipe and stall; one that runs past `timeLimit` is stopped.
    enum Tool {
        struct TimedOut: Error, LocalizedError, Equatable {
            var seconds: TimeInterval
            var errorDescription: String? {
                "The simulator didn't answer within \(Int(seconds.rounded())) seconds, so Snag stopped waiting. If it keeps happening, restart the simulator."
            }
        }

        /// Timed out only if it is still running: one that ended right at the deadline finished in time.
        static func ranOut(_ waited: DispatchTimeoutResult, stillRunning: Bool) -> Bool {
            waited == .timedOut && stillRunning
        }

        struct Failed: Error, Equatable {
            var status: Int32
            var errors: String
        }

        static func run(_ executable: URL, _ arguments: [String], timeLimit: TimeInterval) throws -> Data {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = FileHandle.nullDevice
            let finished = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in finished.signal() }
            try process.run()

            let reading = DispatchGroup()
            let collected = Collected()
            for (pipe, isOutput) in [(out, true), (err, false)] {
                reading.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    collected.set(data, output: isOutput)
                    reading.leave()
                }
            }
            let waited = finished.wait(timeout: .now() + timeLimit)
            if ranOut(waited, stillRunning: process.isRunning) {
                process.terminate()
                if finished.wait(timeout: .now() + 2) != .success { kill(process.processIdentifier, SIGKILL) }
                throw TimedOut(seconds: timeLimit)
            }
            // It ended right at the deadline: its end is on the way, so it finished in time.
            if waited != .success { _ = finished.wait(timeout: .now() + 1) }
            // Whatever it left in the pipes; a moment at most, unless something it started still holds them.
            _ = reading.wait(timeout: .now() + 2)
            guard process.terminationStatus == 0 else {
                throw Failed(status: process.terminationStatus, errors: String(decoding: collected.errors, as: UTF8.self))
            }
            return collected.output
        }

        private final class Collected: @unchecked Sendable {
            private let lock = NSLock()
            private var _output = Data(), _errors = Data()
            var output: Data { lock.withLock { _output } }
            var errors: Data { lock.withLock { _errors } }
            func set(_ data: Data, output: Bool) { lock.withLock { if output { _output = data } else { _errors = data } } }
        }
    }
}
