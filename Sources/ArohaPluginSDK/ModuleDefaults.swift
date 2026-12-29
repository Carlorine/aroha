import Foundation
import ArohaCore

/// Tells once whether this Mac had Aroha before, for modules that were on by default in earlier versions and no longer
/// are. Whoever never touched their switches keeps them on.
public enum ModuleDefaults {
    public enum User: String, Sendable { case new, existing }

    /// Holds the answer. It is not a `SettingKey`, so a backup neither carries nor changes it.
    static let marker = "modules.firstUser"
    static func enabledKey(_ id: String) -> String { "plugin.\(id).enabled" }

    /// Call before anything else writes a setting or a file. `domain` is the app's own part of `defaults`: launch
    /// arguments and system-wide settings say nothing about earlier use.
    @discardableResult
    public static func settle(keepingOn ids: [String], defaults: UserDefaults = .standard,
                              domain: String = Bundle.main.bundleIdentifier ?? "",
                              support: URL = ArohaPaths.appSupport) -> User {
        let stored = defaults.persistentDomain(forName: domain) ?? [:]
        if let known = (stored[marker] as? String).flatMap(User.init) { return known }
        let user: User = hasSettings(stored) || hasFiles(support) ? .existing : .new
        if user == .existing {
            for id in ids where stored[enabledKey(id)] == nil { defaults.set(true, forKey: enabledKey(id)) }
        }
        // Last, so that a run that was cut short is done again.
        defaults.set(user.rawValue, forKey: marker)
        return user
    }

    public static func isNewUser(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: marker) == User.new.rawValue
    }

    /// Has the user ever used this module's switch?
    public static func hasChoice(_ id: String, _ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey(id)) != nil
    }

    /// Every earlier version stored the accent colour at launch.
    private static func hasSettings(_ stored: [String: Any]) -> Bool {
        stored.keys.contains { SettingKey(rawValue: $0) != nil || $0.hasPrefix("plugin.") }
    }

    /// Empty folders don't count: asking for their path creates them.
    private static func hasFiles(_ folder: URL) -> Bool {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else { return false }
        for case let file as URL in files where file.lastPathComponent != ".DS_Store" {
            if (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true { return true }
        }
        return false
    }
}
