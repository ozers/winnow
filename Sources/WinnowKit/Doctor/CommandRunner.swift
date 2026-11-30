import Foundation

/// What a system command printed, or why there is nothing to read.
public enum CommandOutcome: Sendable, Equatable {
    case finished(status: Int32, stdout: String)
    /// Still running when the deadline passed, and was killed.
    case timedOut
    /// Could not be started at all.
    case failedToLaunch(String)

    /// Standard output of a command that ran to completion, whatever its
    /// exit status. `mdutil` reports a broken volume on stdout and still
    /// exits non-zero, so the status alone would throw the answer away.
    public var output: String? {
        if case .finished(_, let stdout) = self { return stdout }
        return nil
    }
}

/// Runs the read-only system tools the doctor asks questions of.
///
/// A protocol so the diagnosis can be tested against recorded output instead
/// of whatever state this Mac happens to be in.
public protocol CommandRunner: Sendable {
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) -> CommandOutcome
}

/// The real thing. Every call has a deadline, because `mdfind` and `mdutil`
/// talk to `mds`, and a wedged `mds` — one of the problems being diagnosed —
/// otherwise hangs the doctor along with it.
public struct SystemCommandRunner: CommandRunner {
    public init() {}

    public func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) -> CommandOutcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stdout = Pipe()
        process.standardOutput = stdout
        // Discarded: mdfind writes locale chatter there on every call.
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do {
            try process.run()
        } catch {
            return .failedToLaunch(error.localizedDescription)
        }

        // Drain the pipe while waiting, so a chatty command cannot fill the
        // pipe buffer and block forever on its own write.
        let collected = OutputBox()
        let reader = DispatchQueue(label: "winnow.command-runner")
        let drained = DispatchSemaphore(value: 0)
        let handle = stdout.fileHandleForReading
        reader.async {
            collected.set(handle.readDataToEndOfFile())
            drained.signal()
        }

        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = exited.wait(timeout: .now() + 1)
            return .timedOut
        }
        _ = drained.wait(timeout: .now() + 1)
        return .finished(
            status: process.terminationStatus,
            stdout: String(decoding: collected.get(), as: UTF8.self)
        )
    }
}

private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func set(_ value: Data) { lock.lock(); data = value; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}

/// A command Winnow tells you about and does not run.
///
/// The doctor is read-only. Anything that changes the system is handed over
/// as text, with the reason, and with whether it will ask for an
/// administrator password — so the person running it knows what they are
/// agreeing to before they paste it.
public struct Remedy: Sendable, Equatable {
    public var command: String
    public var why: String
    public var needsAdmin: Bool

    public init(command: String, why: String, needsAdmin: Bool) {
        self.command = command
        self.why = why
        self.needsAdmin = needsAdmin
    }
}
