import Foundation

/// The built-in list of things worth reclaiming.
///
/// Scope is deliberate: caches and build products belonging to developer tools,
/// plus a short list of system caches that are safe by construction. Documents,
/// photos, mail and iCloud content are not in here and will not be, because a
/// tool that offers to delete those has to be trusted rather than understood.
///
/// The one kind of personal data Winnow does list is a device backup (see
/// ``DeviceBackups``): a forgotten copy of a phone is often the largest thing
/// in `~/Library`. It is shown with what it holds, never selected in bulk,
/// and removed only by name.
public enum Catalog {

    public static let targets: [Target] = xcode + simulators + flutterDart + javascript
        + python + rustGo + jvmAndroid + containers + packageManagers + aiTools
        + creativeTools + browsers + system

    // MARK: - Xcode

    static let xcode: [Target] = [
        Target(
            key: "xcode.derived-data",
            title: "Xcode build products",
            producer: "Xcode",
            paths: ["~/Library/Developer/Xcode/DerivedData"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "Xcode rebuilds on the next build"),
            consequence: "First build of each project is a full build again, and the index has to be rebuilt."
        ),
        Target(
            key: "xcode.archives",
            title: "Xcode archives",
            producer: "Xcode",
            paths: ["~/Library/Developer/Xcode/Archives"],
            tier: .userDecision,
            refill: .staysGone,
            regeneration: .none,
            consequence: "These hold the dSYMs that symbolicate crash reports from shipped builds. Deleting an archive for a version still in the store means its crash logs stay unreadable."
        ),
        Target(
            key: "xcode.device-support",
            title: "Attached-device symbol caches",
            producer: "Xcode",
            paths: [
                "~/Library/Developer/Xcode/iOS DeviceSupport",
                "~/Library/Developer/Xcode/watchOS DeviceSupport",
                "~/Library/Developer/Xcode/tvOS DeviceSupport",
            ],
            tier: .explicit,
            refill: .whenYouBuild,
            regeneration: .manual("Recreated the next time that device is plugged in and Xcode re-reads its symbols, which takes a few minutes per device."),
            consequence: "Debugging on a device is slow once, right after you reconnect it."
        ),
        Target(
            key: "xcode.docs",
            title: "Downloaded documentation",
            producer: "Xcode",
            paths: ["~/Library/Developer/Shared/Documentation/DocSets"],
            tier: .explicit,
            refill: .asYouWork,
            regeneration: .manual("Re-download in Xcode under Settings → Components."),
            consequence: "Offline documentation stops working until re-downloaded."
        ),
        Target(
            key: "swiftpm.cache",
            title: "Swift Package Manager cache",
            producer: "swift build / Xcode",
            paths: [
                "~/Library/Caches/org.swift.swiftpm",
                "~/Library/Developer/Xcode/DerivedData/*/SourcePackages",
            ],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("swift package resolve"),
            consequence: "Dependencies are fetched from the network again on the next resolve."
        ),
    ]

    // MARK: - Simulators

    static let simulators: [Target] = [
        Target(
            key: "simulator.caches",
            title: "Simulator caches",
            producer: "CoreSimulator",
            paths: ["~/Library/Developer/CoreSimulator/Caches"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "rebuilt when a simulator next boots"),
            consequence: "A simulator takes slightly longer to boot once."
        ),
        Target(
            key: "simulator.unavailable",
            title: "Simulators for runtimes you no longer have",
            producer: "CoreSimulator",
            paths: [],
            tier: .explicit,
            refill: .staysGone,
            regeneration: .manual("Recreate a device in Xcode once you install the matching runtime again."),
            consequence: "Nothing. These devices reference runtimes that are already gone, so they cannot boot. Winnow reports them and hands you the command rather than deleting the folders behind simctl's back.",
            cleanupCommand: "xcrun simctl delete unavailable"
        ),
        Target(
            key: "simulator.devices",
            title: "Simulator device data",
            producer: "CoreSimulator",
            paths: ["~/Library/Developer/CoreSimulator/Devices"],
            tier: .userDecision,
            refill: .staysGone,
            regeneration: .manual("Devices are recreated empty; their installed apps and data are not."),
            consequence: "Every simulator is wiped: installed builds, logged-in test accounts, databases, granted permissions. Fine on a clean machine, painful mid-QA."
        ),
    ]

    // MARK: - Flutter and Dart

    static let flutterDart: [Target] = [
        Target(
            key: "pub.cache",
            title: "Dart package cache",
            producer: "dart pub / flutter pub",
            paths: ["~/.pub-cache"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("flutter pub get # or: dart pub cache repair"),
            consequence: """
                Every Dart and Flutter dependency on the machine is downloaded again on the next pub get. Routinely one of the largest items on a Flutter developer's disk and missing from most cleaners' lists.
                """
        ),
        Target(
            key: "flutter.sdk-cache",
            title: "Flutter SDK engine artifacts",
            producer: "flutter",
            paths: ["$FLUTTER_ROOT/bin/cache"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("flutter precache"),
            consequence: """
                Holds the prebuilt engine, Dart SDK and per-platform artifacts for your Flutter checkout. Builds fail until they are re-downloaded, which is a large download. Located from the FLUTTER_ROOT environment variable or the flutter binary on PATH, so a Flutter SDK living outside the home folder is still found.
                """
        ),
        Target(
            key: "dart.analysis",
            title: "Dart analysis cache",
            producer: "the Dart analysis server, for your editor",
            paths: ["~/.dartServer/.analysis-driver"],
            tier: .regenerating,
            refill: .asYouWork,
            regeneration: .automatic(detail: "analysed again when a project is opened"),
            consequence: "The editor takes longer to show errors and completions the first time each Dart or Flutter project is opened again."
        ),
    ]

    // MARK: - JavaScript

    static let javascript: [Target] = [
        Target(
            key: "npm.cache",
            title: "npm cache",
            producer: "npm",
            paths: ["~/.npm/_cacache"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "refilled on the next install"),
            consequence: "The next install downloads instead of reading from disk."
        ),
        Target(
            key: "npm.npx",
            title: "npx packages",
            producer: "npx",
            paths: ["~/.npm/_npx"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "downloaded again the next time npx runs that package"),
            consequence: "Each package you run with npx is downloaded again the first time you next run it. Nothing installed in a project is touched."
        ),
        Target(
            key: "yarn.cache",
            title: "Yarn cache",
            producer: "Yarn",
            paths: ["~/Library/Caches/Yarn", "~/.yarn/berry/cache"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "refilled on the next install"),
            consequence: "The next install downloads instead of reading from disk."
        ),
        Target(
            key: "pnpm.store",
            title: "pnpm content-addressable store",
            producer: "pnpm",
            paths: ["~/Library/pnpm/store", "~/.pnpm-store"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("pnpm install"),
            consequence: "pnpm hard-links node_modules out of this store. Removing it breaks existing node_modules trees until you reinstall, so this is heavier than a plain cache."
        ),
        Target(
            key: "bun.cache",
            title: "Bun install cache",
            producer: "Bun",
            paths: ["~/.bun/install/cache"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "refilled on the next install"),
            consequence: "The next install downloads instead of reading from disk."
        ),
        Target(
            key: "deno.cache",
            title: "Deno cache",
            producer: "Deno",
            paths: ["~/Library/Caches/deno"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "refilled when a script needs it"),
            consequence: "Remote modules and npm packages are downloaded and compiled again on the next run."
        ),
        Target(
            key: "corepack.cache",
            title: "Corepack downloads",
            producer: "Corepack, for pnpm and Yarn",
            paths: ["~/.cache/node/corepack"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "downloaded again when a project asks for it"),
            consequence: "The pnpm or Yarn version a project pins is downloaded again the next time it is used."
        ),
        Target(
            key: "prisma.engines",
            title: "Prisma engines",
            producer: "Prisma",
            paths: ["~/.cache/prisma"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "downloaded again by prisma generate"),
            consequence: "The engine for each Prisma version is downloaded again on the next generate."
        ),
        Target(
            key: "node-gyp.headers",
            title: "Node.js headers",
            producer: "node-gyp",
            paths: ["~/Library/Caches/node-gyp"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "downloaded again when a native module is built"),
            consequence: "The next native module that has to be compiled downloads the headers first."
        ),
        Target(
            key: "cypress.app",
            title: "Cypress test runners",
            producer: "Cypress",
            paths: ["~/Library/Caches/Cypress"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("npx cypress install"),
            consequence: "Cypress does not start until its app is downloaded again, several hundred megabytes for each version."
        ),
        Target(
            key: "playwright.browsers",
            title: "Playwright browser builds",
            producer: "Playwright",
            paths: ["~/Library/Caches/ms-playwright"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("npx playwright install"),
            consequence: "Browser tests fail until the browsers are downloaded again — a few hundred megabytes."
        ),
        Target(
            key: "puppeteer.browsers",
            title: "Puppeteer browser builds",
            producer: "Puppeteer",
            paths: ["~/.cache/puppeteer"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("npx puppeteer browsers install chrome"),
            consequence: "Puppeteer scripts fail until Chrome is downloaded again."
        ),
        Target(
            key: "electron.downloads",
            title: "Electron binary downloads",
            producer: "electron / electron-builder",
            paths: ["~/Library/Caches/electron", "~/Library/Caches/electron-builder"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "re-downloaded on the next build"),
            consequence: "The next Electron build downloads its runtime again."
        ),
    ]

    // MARK: - Python

    static let python: [Target] = [
        Target(
            key: "pip.cache",
            title: "pip wheel cache",
            producer: "pip",
            paths: ["~/Library/Caches/pip"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "refilled on the next install"),
            consequence: "Packages are downloaded and wheels rebuilt on the next install."
        ),
        Target(
            key: "uv.cache",
            title: "uv cache",
            producer: "uv",
            // The first is where uv keeps it, on a Mac as on Linux.
            paths: ["~/.cache/uv", "~/Library/Caches/uv"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "refilled on the next install"),
            consequence: "Packages are downloaded again on the next install. Environments you already have keep working."
        ),
        Target(
            key: "poetry.cache",
            title: "Poetry cache",
            producer: "Poetry",
            paths: ["~/Library/Caches/pypoetry/cache", "~/Library/Caches/pypoetry/artifacts"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "refilled on the next install"),
            consequence: "Packages are downloaded again on the next install. The virtual environments Poetry keeps next to this are not touched."
        ),
        Target(
            key: "precommit.cache",
            title: "pre-commit environments",
            producer: "pre-commit",
            paths: ["~/.cache/pre-commit"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("pre-commit install-hooks"),
            consequence: "The next commit in each project waits while its hooks are installed again."
        ),
        Target(
            key: "python.pycache",
            title: "Compiled bytecode caches",
            producer: "CPython",
            paths: [],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "regenerated on first import"),
            consequence: "First import of each module is marginally slower. Found by scan rather than at a fixed path, since these live inside projects.",
            cleanupCommand: #"find . -type d -name __pycache__ -prune -exec rm -rf {} +"#
        ),
    ]

    // MARK: - Rust and Go

    static let rustGo: [Target] = [
        Target(
            key: "cargo.registry",
            title: "Cargo registry cache",
            producer: "Cargo",
            paths: ["~/.cargo/registry/cache", "~/.cargo/registry/src", "~/.cargo/git/checkouts", "~/.cargo/git/db"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("cargo fetch"),
            consequence: "Crates are downloaded again on the next build."
        ),
        Target(
            key: "go.build-cache",
            title: "Go build cache",
            producer: "go",
            paths: ["~/Library/Caches/go-build"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("go clean -cache"),
            consequence: "The next build compiles everything from scratch."
        ),
        Target(
            key: "go.modules",
            title: "Go module cache",
            producer: "go",
            paths: ["~/go/pkg/mod"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("go mod download"),
            consequence: "Modules are re-downloaded. Note these are checked out read-only; delete with the go command rather than by hand."
        ),
    ]

    // MARK: - JVM and Android

    static let jvmAndroid: [Target] = [
        Target(
            key: "gradle.caches",
            title: "Gradle caches",
            producer: "Gradle",
            paths: ["~/.gradle/caches"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "refilled on the next build"),
            consequence: "The next Gradle build downloads dependencies and recompiles — often the slowest single rebuild on a developer Mac."
        ),
        Target(
            key: "gradle.wrappers",
            title: "Gradle versions",
            producer: "the Gradle wrapper",
            paths: ["~/.gradle/wrapper/dists"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "downloaded again by ./gradlew"),
            consequence: "The next build of each project downloads the Gradle version it asks for, about 150 MB each."
        ),
        Target(
            key: "kotlin.native",
            title: "Kotlin/Native toolchains",
            producer: "Kotlin/Native",
            paths: ["~/.konan"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "downloaded again by the next Kotlin/Native build"),
            consequence: "The next Kotlin Multiplatform build for iOS or desktop downloads its compiler and dependencies again, over a gigabyte."
        ),
        Target(
            key: "coursier.cache",
            title: "Coursier cache",
            producer: "Coursier, for Scala tools",
            paths: ["~/Library/Caches/Coursier"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "refilled on the next build"),
            consequence: "Scala dependencies are downloaded again on the next build."
        ),
        Target(
            key: "maven.repository",
            title: "Maven local repository",
            producer: "Maven",
            paths: ["~/.m2/repository"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("mvn dependency:go-offline"),
            consequence: "Dependencies are downloaded again. Any artifact you installed locally with mvn install is gone until rebuilt."
        ),
        Target(
            key: "android.system-images",
            title: "Android emulator system images",
            producer: "Android SDK",
            paths: ["~/Library/Android/sdk/system-images"],
            tier: .explicit,
            refill: .whenYouBuild,
            regeneration: .manual("Re-download through Android Studio's SDK Manager, or sdkmanager."),
            consequence: "Emulators using those API levels will not start until the image is downloaded again. Usually the largest single item on an Android developer's disk."
        ),
        Target(
            key: "android.avd",
            title: "Android virtual devices",
            producer: "Android Emulator",
            paths: ["~/.android/avd"],
            tier: .userDecision,
            refill: .staysGone,
            regeneration: .manual("Recreate the device in Android Studio's Device Manager; its installed apps and data are not recoverable."),
            consequence: """
                Each AVD carries a disk image with whatever you installed and logged into. Recreating the device is easy; its contents are gone.
                """
        ),
        Target(
            key: "jetbrains.caches",
            title: "JetBrains IDE indexes",
            producer: "IntelliJ, Android Studio, others",
            paths: ["~/Library/Caches/JetBrains"],
            tier: .rebuildCost,
            refill: .asYouWork,
            regeneration: .automatic(detail: "the IDE reindexes on next open"),
            consequence: "The IDE reindexes your projects on next launch, which is slow but unattended."
        ),
    ]

    // MARK: - Containers

    static let containers: [Target] = [
        Target(
            key: "docker.prune",
            title: "Unused Docker images, containers and build cache",
            producer: "Docker",
            paths: [],
            tier: .explicit,
            refill: .whenYouBuild,
            regeneration: .manual("Images are pulled again, and layers you built locally are rebuilt, on next use."),
            consequence: "Winnow never touches Docker's disk image directly: Docker.raw is a sparse file the daemon manages, and editing it behind the daemon's back corrupts it. The command is reported instead.",
            cleanupCommand: "docker system prune"
        ),
    ]

    // MARK: - Package managers

    static let packageManagers: [Target] = [
        Target(
            key: "homebrew.cache",
            title: "Homebrew downloads",
            producer: "Homebrew",
            paths: ["~/Library/Caches/Homebrew"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .command("brew cleanup -s"),
            consequence: "Bottles are downloaded again on the next install or upgrade."
        ),
        Target(
            key: "composer.cache",
            title: "Composer cache",
            producer: "Composer",
            paths: ["~/Library/Caches/composer"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "refilled on the next install"),
            consequence: "PHP packages are downloaded again on the next install."
        ),
        Target(
            key: "golangci.cache",
            title: "golangci-lint cache",
            producer: "golangci-lint",
            paths: ["~/Library/Caches/golangci-lint"],
            tier: .regenerating,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "rebuilt on the next run"),
            consequence: "The next lint of each project runs from scratch."
        ),
        Target(
            key: "bazelisk.downloads",
            title: "Bazel versions",
            producer: "Bazelisk",
            paths: ["~/Library/Caches/bazelisk"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "downloaded again by bazelisk"),
            consequence: "The next build downloads the Bazel version the project asks for."
        ),
        Target(
            key: "cocoapods.cache",
            title: "CocoaPods cache",
            producer: "CocoaPods",
            paths: ["~/Library/Caches/CocoaPods"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("pod install"),
            consequence: "Pods are downloaded again on the next install."
        ),
        Target(
            key: "cocoapods.repos",
            title: "CocoaPods spec repositories",
            producer: "CocoaPods",
            paths: ["~/.cocoapods/repos"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("pod repo update"),
            consequence: """
                The podspec index, cloned from git. Re-cloning it is slow but unattended. Separate from the download cache, and usually larger.
                """
        ),
        Target(
            key: "carthage.cache",
            title: "Carthage cache",
            producer: "Carthage",
            paths: ["~/Library/Caches/org.carthage.CarthageKit"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .command("carthage bootstrap"),
            consequence: "Dependencies are fetched and rebuilt on the next bootstrap."
        ),
    ]

    // MARK: - AI and editor tooling

    /// VS Code and the editors built from it, by the folder each keeps in
    /// Application Support, which is also its name except for VS Code's.
    static let editorsBuiltOnVSCode = ["Code", "Cursor", "Windsurf", "Kiro"]

    /// What any of them makes again at its next launch. `CachedData` is the
    /// one Chromium does not have: compiled scripts, a folder per version of
    /// the editor, none of which the next version uses.
    static let editorCacheFolders = ["Cache", "CachedData", "CachedExtensionVSIXs", "Code Cache", "GPUCache"]

    static let editorCaches: [Target] = editorsBuiltOnVSCode.map { editor in
        let name = editor == "Code" ? "VS Code" : editor
        return Target(
            key: editor == "Code" ? "vscode.caches" : "\(editor.lowercased()).caches",
            title: "\(name) caches",
            producer: name,
            paths: editorCacheFolders.map { "~/Library/Application Support/\(editor)/\($0)" },
            tier: .regenerating,
            refill: .asYouWork,
            regeneration: .automatic(detail: "rebuilt on next launch"),
            consequence: "First launch after cleaning is slower. Settings, extensions, chats and workspace state are untouched."
        )
    }

    static let aiTools: [Target] = editorCaches + [
        Target(
            key: "claude.vm",
            title: "Claude's virtual machine",
            producer: "the Claude app, for Cowork",
            paths: ["~/Library/Application Support/Claude/vm_bundles"],
            tier: .userDecision,
            refill: .asYouWork,
            regeneration: .manual("Claude downloads it again the next time Cowork needs it."),
            consequence: "The next Cowork session waits for a download of over a gigabyte, and the machine takes the same room again. Work a session left only inside the machine is lost; files it saved to your own folders are not in here.",
            quitFirst: ["Claude"]
        ),
        Target(
            key: "huggingface.hub",
            title: "Hugging Face model cache",
            producer: "huggingface_hub",
            paths: ["~/.cache/huggingface/hub"],
            tier: .explicit,
            refill: .whenYouBuild,
            regeneration: .manual("Models re-download on next use — frequently tens of gigabytes over the network."),
            consequence: "Any script that loads a cached model will stall on a large download. Often the biggest item on a machine that does ML work."
        ),
        Target(
            key: "ollama.models",
            title: "Ollama models",
            producer: "Ollama",
            paths: ["~/.ollama/models"],
            tier: .userDecision,
            refill: .staysGone,
            regeneration: .command("ollama pull <model>"),
            consequence: "Local models stop working until pulled again, at several gigabytes each. Listed, never auto-selected."
        ),
    ]

    // MARK: - Creative tools

    static let creativeTools: [Target] = [
        Target(
            key: "adobe.media-cache",
            title: "Adobe media cache",
            producer: "Premiere Pro, After Effects, Audition, Media Encoder",
            paths: [
                "~/Library/Application Support/Adobe/Common/Media Cache Files",
                "~/Library/Application Support/Adobe/Common/Media Cache",
            ],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "rebuilt when a project that uses the media is opened"),
            consequence: "Opening a project is slow once while audio is conformed and waveforms are drawn again. Projects and the media they use are not touched."
        ),
        Target(
            key: "unity.packages",
            title: "Unity package cache",
            producer: "Unity Package Manager",
            paths: ["~/Library/Unity/cache"],
            tier: .rebuildCost,
            refill: .whenYouBuild,
            regeneration: .automatic(detail: "re-downloaded when a project that needs them is opened"),
            consequence: "The next project you open downloads its packages again. Asset Store downloads are kept elsewhere and are not touched."
        ),
    ]

    // MARK: - Browsers

    static let browsers: [Target] = [
        Target(
            key: "chrome.ai-model",
            title: "Chrome's on-device AI model",
            producer: "Google Chrome, for the AI features that run on this Mac",
            paths: ["~/Library/Application Support/Google/Chrome/OptGuideOnDeviceModel"],
            tier: .userDecision,
            refill: .asYouWork,
            regeneration: .manual("Chrome downloads it again by itself, about 4 GB, while On-device AI is on."),
            consequence: "It comes back unless you also turn off On-device AI in Chrome, under Settings > System. Until then, AI features that run on this Mac do not work. Bookmarks, passwords and history are kept elsewhere and are not touched."
        ),
        Target(
            key: "google.updater",
            title: "Google update downloads",
            producer: "Google's updater, for Chrome",
            paths: ["~/Library/Application Support/Google/GoogleUpdater/crx_cache"],
            tier: .rebuildCost,
            refill: .asYouWork,
            regeneration: .automatic(detail: "kept again with the next update"),
            consequence: "The next Chrome update downloads the whole browser instead of only what changed."
        ),
        Target(
            key: "browser.caches",
            title: "Browser caches",
            producer: "Safari, Chrome, Brave, Firefox",
            paths: [
                "~/Library/Caches/com.apple.Safari",
                "~/Library/Caches/Google/Chrome",
                "~/Library/Caches/BraveSoftware",
                "~/Library/Caches/Firefox",
            ],
            tier: .regenerating,
            refill: .asYouWork,
            regeneration: .automatic(detail: "refilled as you browse"),
            consequence: "Pages load from the network once. Cookies, passwords, history and open tabs live elsewhere and are not touched."
        ),
    ]

    // MARK: - System

    static let system: [Target] = [
        Target(
            key: "user.caches",
            title: "Application caches",
            producer: "installed applications",
            paths: ["~/Library/Caches"],
            tier: .regenerating,
            refill: .immediately,
            regeneration: .automatic(detail: "each application rebuilds its own"),
            consequence: "Some applications are slower on first launch. A few treat their cache as storage and will be unhappy; those are listed separately rather than cleaned wholesale."
        ),
        Target(
            key: "user.logs",
            title: "Application logs",
            producer: "installed applications",
            paths: ["~/Library/Logs"],
            tier: .regenerating,
            refill: .immediately,
            regeneration: .automatic(detail: "written fresh as applications run"),
            consequence: "Past diagnostic logs are gone. Relevant only if you are mid-investigation of a crash."
        ),
        Target(
            key: "saved-state",
            title: "Saved application state",
            producer: "macOS window restoration",
            paths: ["~/Library/Saved Application State"],
            tier: .regenerating,
            refill: .asYouWork,
            regeneration: .automatic(detail: "recreated as you quit applications"),
            consequence: "Applications reopen with fresh windows instead of restoring your last layout."
        ),
        Target(
            key: "trash",
            title: "Trash",
            producer: "Finder",
            paths: ["~/.Trash"],
            tier: .userDecision,
            refill: .staysGone,
            regeneration: .none,
            consequence: "This is the undo buffer for every deletion you have made. Emptying it cannot be undone. Winnow empties it only when you say so: with its own switch in Clean Up, or by name on the command line."
        ),
    ]

    /// The one target a clean-up names by key: see ``CleanupProposal``.
    public static let trashKey = "trash"

    public static func target(forKey key: String) -> Target? {
        targets.first { $0.key == key }
    }

    /// Targets whose only recovery path is a command the user runs themselves.
    /// Winnow reports these and never deletes the underlying folders, because
    /// going behind a tool's own bookkeeping is how a cleaner corrupts a
    /// toolchain.
    public static var commandOnly: [Target] {
        targets.filter { $0.paths.isEmpty }
    }
}
