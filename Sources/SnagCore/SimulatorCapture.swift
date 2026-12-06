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
        guard let listing = try? run(["simctl", "list", "devices", "booted", "-j"]) else { throw Failure.noXcode }
        let devices = parseBooted(listing)
        guard !devices.isEmpty else { throw Failure.nothingBooted }
        return devices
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

    /// One simulator's screen, as it is now, written to `file`. False if it gave nothing.
    public static func capture(_ device: Device, to file: URL) -> Bool {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? run(["simctl", "io", device.udid, "screenshot", file.path])) != nil
            && FileManager.default.fileExists(atPath: file.path)
    }

    /// Those of `devices` that gave a screenshot, each with its file, in a new folder.
    public static func capture(_ devices: [Device], into folder: URL = AppFolders.captures) throws -> [(device: Device, file: URL)] {
        let target = try newFolder(in: folder)
        var shots: [(device: Device, file: URL)] = []
        for (device, name) in zip(devices, fileNames(for: devices)) {
            let file = target.appendingPathComponent(name)
            if capture(device, to: file) { shots.append((device, file)) }
        }
        guard !shots.isEmpty else { throw Failure.noScreenshots }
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

    @discardableResult
    static func run(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.noXcode }
        return data
    }
}
