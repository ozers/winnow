import Foundation

/// Old versions of editor extensions that the editor itself has retired.
///
/// VS Code and the editors built from it (Cursor, Windsurf, Kiro, VSCodium)
/// install an update next to the version it replaces, write the old folder's
/// name into `extensions/.obsolete`, and drop it from `extensions/extensions.json`.
/// The old folder is meant to go at a later start, and often does not: an AI
/// extension that updates weekly leaves a gigabyte a month behind.
///
/// A folder is listed only when both of the editor's own records agree: it is
/// marked obsolete, and the list of installed extensions does not name it.
/// If either file is missing or cannot be read, nothing is listed.
public enum StaleExtensions {

    public static let keyPrefix = "editor.old-extensions."

    /// Editors by the folder they keep in the home folder.
    static let editors: [(folder: String, name: String, app: String)] = [
        (".vscode", "VS Code", "Visual Studio Code"),
        (".vscode-insiders", "VS Code Insiders", "Visual Studio Code - Insiders"),
        (".vscode-oss", "VSCodium", "VSCodium"),
        (".cursor", "Cursor", "Cursor"),
        (".windsurf", "Windsurf", "Windsurf"),
        (".kiro", "Kiro", "Kiro"),
        (".antigravity", "Antigravity", "Antigravity"),
    ]

    /// - Parameter running: an editor that is open may still be running an old
    ///   version until its window reloads, so its old versions are offered one
    ///   by one instead of with the rest.
    public static func currentTargets(home: String = NSHomeDirectory(), running: RunningPrograms = .now()) -> [Target] {
        editors.compactMap { editor in
            let paths = stale(in: home + "/" + editor.folder + "/extensions")
            guard !paths.isEmpty else { return nil }
            var target = target(editor: editor.name, key: keyPrefix + editor.folder.dropFirst(), paths: paths)
            target.isSuperseded = !running.isOpen(app: editor.app)
            return target
        }
    }

    /// The retired version folders in one editor's `extensions` folder.
    static func stale(in extensions: String) -> [String] {
        guard AppCaches.isRealDirectory(extensions),
              let obsolete = json(extensions + "/.obsolete") as? [String: Any],
              let installed = json(extensions + "/extensions.json") as? [[String: Any]] else { return [] }

        var referenced: Set<String> = []
        for entry in installed {
            if let relative = entry["relativeLocation"] as? String { referenced.insert(relative) }
            if let location = entry["location"] as? [String: Any], let path = location["path"] as? String {
                referenced.insert((path as NSString).lastPathComponent)
            }
        }

        return obsolete.compactMap { name, flag -> String? in
            guard flag as? Bool == true,
                  !name.isEmpty, !name.hasPrefix("."), !name.contains("/"),
                  !referenced.contains(name) else { return nil }
            let path = extensions + "/" + name
            return AppCaches.isRealDirectory(path) ? path : nil
        }
        .sorted()
    }

    static func target(editor: String, key: String, paths: [String]) -> Target {
        Target(
            key: key,
            title: "Old \(editor) extension versions",
            producer: "\(editor), which kept them after installing newer ones",
            paths: paths,
            tier: .userDecision,
            refill: .staysGone,
            regeneration: .manual("Nothing to bring back: \(editor) already has the newer version of each."),
            consequence: "\(paths.count) folder\(paths.count == 1 ? "" : "s") \(editor) has marked as replaced and no longer lists as installed. Your extensions and their settings are not touched. A \(editor) window that was open before an extension updated may still be running the old version until it reloads.",
            preservesContainer: false
        )
    }

    private static func json(_ path: String) -> Any? {
        guard AppCaches.isRegularFile(path), let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
}
