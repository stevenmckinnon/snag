import Foundation

/// Whether this run of Snag may check for updates, decided once at launch.
///
/// Updates are for the released app someone installed, and nothing else. They stay completely off
/// (Sparkle isn't even loaded) for `swift run` and the bare binary, a build without a feed (every
/// build but `scripts/release.sh`'s), a test launch (`SNAG_SUPPORT_DIR`), and every command-line
/// mode (`--mcp`, `--inspect`, the renders), which never reach the app anyway.
public enum UpdatePolicy {
    public enum Decision: Equatable, Sendable {
        case active
        /// Leave Sparkle unloaded, for this reason (shown in Settings).
        case inert(String)

        public var isActive: Bool { self == .active }
    }

    public static func decide(bundlePath: String, info: [String: Any], arguments: [String], isolated: Bool) -> Decision {
        guard bundlePath.hasSuffix(".app") || bundlePath.hasSuffix(".app/") else {
            return .inert("Not a built app")
        }
        let feed = (info["SUFeedURL"] as? String) ?? "", key = (info["SUPublicEDKey"] as? String) ?? ""
        guard !feed.isEmpty, !key.isEmpty else { return .inert("This copy was built from source") }
        if isolated { return .inert("Test launch") }
        // Settings passed as arguments (`-screenLimit 5`) have one dash; commands have two.
        if let flag = arguments.dropFirst().first(where: { $0.hasPrefix("--") }) {
            return .inert("Developer run (\(flag))")
        }
        return .active
    }
}

/// Snag's settings lived under another bundle identifier until 0.3.0. The first launch under the
/// new one copies them across, so the model, limits and "agent set up" survive the change.
/// (macOS permissions and web sign-ins are tied to the identifier and can't be carried.)
public enum SettingsCarryOver {
    public static let oldDomain = "com.stevemckinnon.snag"
    public static let doneKey = "settingsCarriedOver"

    /// What to write into the new settings: everything of ours from the old ones that the new
    /// don't already have. Empty once done, or when there is nothing old.
    public static func toCopy(old: [String: Any]?, new: [String: Any]) -> [String: Any] {
        guard new[doneKey] == nil, let old else { return [:] }
        // The system's own keys (window frames, Apple's) are left behind.
        return old.filter { key, _ in new[key] == nil && !key.hasPrefix("NS") && !key.hasPrefix("Apple") && !key.hasPrefix("SU") }
    }

    /// Once, at launch, in the released bundle only.
    public static func run(bundleID: String?, defaults: UserDefaults = .standard) {
        guard let bundleID, bundleID != oldDomain, !AppFolders.isOverridden else { return }
        let new = defaults.persistentDomain(forName: bundleID) ?? [:]
        guard new[doneKey] == nil else { return }
        for (key, value) in toCopy(old: defaults.persistentDomain(forName: oldDomain), new: new) {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: doneKey)
    }
}
