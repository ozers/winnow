import Foundation

/// A kind of folder a build tool makes inside a project.
///
/// Recognised by evidence, never by name alone: `build` is also where people
/// put things. Each kind asks for the project file of the tool that makes it
/// next to the folder, and where that still leaves doubt, for something only
/// that tool writes inside it.
public struct BuildKind: Sendable, Identifiable {
    public var id: String
    public var title: String
    /// What brings it back, as a command to run in the project.
    public var restore: String
    /// Whether finished release builds can end up in here, next to what is
    /// only intermediate. See ``ReleaseProducts``.
    public var mayHoldReleases: Bool
    /// The folder's own name, and whether the names around and inside it
    /// prove what it is.
    let matches: @Sendable (_ name: String, _ siblings: Set<String>, _ path: String) -> Bool

    public static let all: [BuildKind] = [
        BuildKind(id: "flutter.build", title: "Flutter build output", restore: "flutter build", mayHoldReleases: true) { name, siblings, _ in
            name == "build" && siblings.contains("pubspec.yaml")
        },
        BuildKind(id: "dart.tool", title: "Dart tool files", restore: "flutter pub get", mayHoldReleases: false) { name, siblings, path in
            name == ".dart_tool" && siblings.contains("pubspec.yaml") && has(path, anyOf: ["package_config.json", "version", "flutter_build"])
        },
        BuildKind(id: "node.modules", title: "npm packages", restore: "npm install", mayHoldReleases: false) { name, siblings, _ in
            name == "node_modules" && siblings.contains("package.json")
        },
        BuildKind(id: "web.build", title: "Web build output", restore: "npm run build", mayHoldReleases: false) { name, siblings, path in
            guard siblings.contains("package.json") else { return false }
            switch name {
            case ".next": return has(path, anyOf: ["BUILD_ID", "cache", "server", "dev"])
            case ".nuxt", ".svelte-kit", ".turbo", ".parcel-cache", ".astro": return true
            default: return false
            }
        },
        BuildKind(id: "swift.build", title: "Swift build output", restore: "swift build", mayHoldReleases: true) { name, siblings, _ in
            name == ".build" && siblings.contains("Package.swift")
        },
        BuildKind(id: "rust.target", title: "Rust build output", restore: "cargo build", mayHoldReleases: false) { name, siblings, path in
            name == "target" && siblings.contains("Cargo.toml") && has(path, anyOf: ["CACHEDIR.TAG", ".rustc_info.json"])
        },
        BuildKind(id: "maven.target", title: "Maven build output", restore: "mvn package", mayHoldReleases: true) { name, siblings, path in
            name == "target" && siblings.contains("pom.xml") && has(path, anyOf: ["classes", "maven-status", "generated-sources"])
        },
        BuildKind(id: "gradle.build", title: "Gradle build output", restore: "./gradlew build", mayHoldReleases: true) { name, siblings, path in
            name == "build" && !siblings.isDisjoint(with: gradleFiles)
                && has(path, anyOf: ["intermediates", "classes", "generated", "kotlin", "tmp", "reports"])
        },
        BuildKind(id: "gradle.project-cache", title: "Gradle project cache", restore: "./gradlew build", mayHoldReleases: false) { name, siblings, _ in
            name == ".gradle" && !siblings.isDisjoint(with: gradleFiles)
        },
        BuildKind(id: "cocoapods.pods", title: "CocoaPods", restore: "pod install", mayHoldReleases: false) { name, siblings, path in
            name == "Pods" && siblings.contains("Podfile") && has(path, anyOf: ["Manifest.lock", "Pods.xcodeproj"])
        },
        BuildKind(id: "python.venv", title: "Python virtual environment", restore: "python3 -m venv, then install its requirements", mayHoldReleases: false) { name, siblings, path in
            // Without a list of what was in it there is no way back.
            (name == ".venv" || name == "venv") && has(path, anyOf: ["pyvenv.cfg"])
                && !siblings.isDisjoint(with: ["requirements.txt", "pyproject.toml", "Pipfile", "setup.py", "uv.lock"])
        },
        // Last, because it goes by what is inside and takes any name: people
        // point `-derivedDataPath` wherever they like.
        BuildKind(id: "xcode.derived-data", title: "Xcode build output", restore: "xcodebuild build", mayHoldReleases: true) { _, _, path in
            has(path, allOf: ["Build", "info.plist"]) && has(path, anyOf: ["ModuleCache.noindex", "Index.noindex", "SDKStatCaches.noindex", "SourcePackages"])
        },
    ]

    private static let gradleFiles: Set<String> = ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"]

    /// The kind of the folder at `path`, given the names beside it.
    static func of(_ path: String, siblings: Set<String>) -> BuildKind? {
        let name = (path as NSString).lastPathComponent
        return all.first { $0.matches(name, siblings, path) }
    }

    private static func has(_ folder: String, anyOf names: [String]) -> Bool {
        names.contains { AppCaches.exists(folder + "/" + $0) }
    }

    private static func has(_ folder: String, allOf names: [String]) -> Bool {
        names.allSatisfy { AppCaches.exists(folder + "/" + $0) }
    }
}

/// Finished builds that sit among intermediate ones.
///
/// `flutter build` leaves the archive it made for the App Store in the same
/// `build` folder as gigabytes of object files. The archive holds the dSYMs
/// that make that version's crash reports readable, and building again does
/// not make the same one, so it is not build output in the sense that counts.
enum ReleaseProducts {

    static func isOne(_ name: String, path: String) -> Bool {
        let lowered = name.lowercased()
        switch (lowered as NSString).pathExtension {
        case "xcarchive", "ipa", "aab", "dsym", "pkg", "dmg": return true
        case "apk": return lowered.contains("release") || path.lowercased().contains("/release/")
        case "jks", "keystore", "p8", "p12": return true
        // The one inside an app is a copy the build put there.
        case "mobileprovision": return lowered != "embedded.mobileprovision"
        // `--split-debug-info` output: app.ios-arm64.symbols. Flutter's own
        // canvaskit.js.symbols is downloaded with the SDK.
        case "symbols": return lowered.hasPrefix("app.")
        case "zip": return lowered.contains("dsym") || lowered.contains("symbols")
        default: return lowered == "mapping.txt"
        }
    }

    /// Folders that hold no release, only what one was made from, or builds
    /// for testing. Not looked into.
    ///
    /// `Release-iphoneos` is not one of them, although an archive is made
    /// from it: the archive next to it is often of another build, and then
    /// the dSYMs in here are the only ones there are.
    private static let intermediate: Set<String> = [
        "intermediates", "Debug", "Debug-iphoneos", "Debug-iphonesimulator", "Release-iphonesimulator",
        "Profile", "Profile-iphoneos", "XCBuildData", "Pods.build", "Runner.build", "node_modules", ".cxx",
        // Xcode's derived data.
        "Intermediates.noindex", "Index.noindex", "ModuleCache.noindex", "SDKStatCaches.noindex", "SourcePackages",
        // Swift packages: others' code, and the debug build.
        "artifacts", "checkouts", "repositories", "debug", "index-build",
    ]

    struct Split: Equatable {
        /// What can go: the folder itself, or, when a release is in it, every
        /// entry that does not lead to one.
        var removable: [String]
        var kept: [String]
    }

    /// Divides `folder` into what can go and the releases that stay. `nil`
    /// when part of it could not be read: what is in there is not known, and
    /// may be a release.
    static func split(_ folder: String) -> Split? {
        guard let entries = DirectoryListing.read(folder) else { return nil }
        var removable: [String] = []
        var kept: [String] = []
        for entry in entries {
            let path = folder + "/" + entry.name
            if isOne(entry.name, path: path) {
                kept.append(path)
            } else if entry.isDirectory, !intermediate.contains(entry.name) {
                guard let inner = split(path) else { return nil }
                removable += inner.removable
                kept += inner.kept
            } else {
                removable.append(path)
            }
        }
        // Nothing to keep in here, so it can go whole.
        return kept.isEmpty ? Split(removable: [folder], kept: []) : Split(removable: removable, kept: kept)
    }
}

/// Names and types in a folder, straight from `readdir`: the project walk
/// opens thousands of folders and needs nothing else about what is in them.
enum DirectoryListing {
    struct Entry: Equatable {
        var name: String
        /// A real folder; a link to one is not.
        var isDirectory: Bool
    }

    /// `nil` when the folder could not be opened.
    static func read(_ path: String) -> [Entry]? {
        guard let directory = opendir(path) else { return nil }
        defer { closedir(directory) }
        var entries: [Entry] = []
        while let raw = readdir(directory) {
            let name = withUnsafePointer(to: &raw.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(raw.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            guard name != ".", name != ".." else { continue }
            var isDirectory = raw.pointee.d_type == DT_DIR
            // Some file systems on external disks do not say.
            if raw.pointee.d_type == DT_UNKNOWN { isDirectory = AppCaches.isRealDirectory(path + "/" + name) }
            entries.append(Entry(name: name, isDirectory: isDirectory))
        }
        return entries.sorted { $0.name < $1.name }
    }
}
