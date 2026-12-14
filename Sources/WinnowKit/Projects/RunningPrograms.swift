import Darwin
import Foundation

/// What is running now, and where: enough to leave alone what is in use.
///
/// Only this user's processes can be read, which is also all that matters: a
/// build in one of their projects runs as them.
public struct RunningPrograms: Sendable {
    public struct Program: Sendable, Equatable {
        /// The executable's path.
        public var path: String
        /// The folder it was started in, or moved to.
        public var folder: String

        public init(path: String, folder: String) {
            self.path = path
            self.folder = folder
        }

        public var name: String { (path as NSString).lastPathComponent }
    }

    public var programs: [Program]

    public init(programs: [Program]) {
        self.programs = programs
    }

    /// A shell left open in a folder is not work going on there.
    private static let shells: Set<String> = ["zsh", "bash", "fish", "sh", "login", "tmux", "nu"]

    /// The program at work in `folder`: running from inside it, or with it as
    /// its current folder.
    public func user(of folder: String) -> String? {
        let prefix = folder + "/"
        return programs.first { program in
            if program.path.hasPrefix(prefix) { return true }
            guard !Self.shells.contains(program.name) else { return false }
            return program.folder == folder || program.folder.hasPrefix(prefix)
        }?.name
    }

    /// True when an app's bundle has a running executable in it.
    public func isOpen(app bundleName: String) -> Bool {
        programs.contains { $0.path.contains("/\(bundleName).app/Contents/") }
    }

    /// True when this very file is being run.
    public func isRunning(_ path: String) -> Bool {
        programs.contains { $0.path == path }
    }

    public static func now() -> RunningPrograms {
        let capacity = Int(proc_listallpids(nil, 0))
        guard capacity > 0 else { return RunningPrograms(programs: []) }
        // Room for processes started between the two calls.
        var pids = [pid_t](repeating: 0, count: capacity + 64)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        let own = getpid()

        let programs = pids.prefix(max(0, count)).compactMap { pid -> Program? in
            guard pid > 0, pid != own else { return nil }
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }

            var info = proc_vnodepathinfo()
            let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            let read = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size)
            let folder = read == size
                ? withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                : ""
            return Program(path: String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self), folder: folder)
        }
        return RunningPrograms(programs: programs)
    }
}
