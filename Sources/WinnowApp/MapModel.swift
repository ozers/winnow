import Foundation
import Observation
import WinnowKit

/// The big-folder map: walked only when asked, because it reads the whole
/// home folder, and kept until asked again.
@Observable
@MainActor
final class MapModel {
    enum Phase {
        case idle
        /// Walking the home folder without Full Disk Access would make macOS
        /// ask about Desktop, Documents, Downloads and every other app's
        /// container, one prompt each. Winnow asks for the one grant instead.
        case needsAccess
        case mapping(folders: Int)
        case done(FolderMap)
    }

    private(set) var phase: Phase = .idle

    var isMapping: Bool {
        if case .mapping = phase { return true }
        return false
    }

    func start() {
        guard !isMapping else { return }
        guard SystemSettings.canReadTrash else {
            phase = .needsAccess
            return
        }
        phase = .mapping(folders: 0)

        let (progress, continuation) = AsyncStream<Int>.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(1))
        let work = Task.detached(priority: .userInitiated) { () -> FolderMap in
            defer { continuation.finish() }
            return FolderMapper.forThisMac().map { continuation.yield($0.directoriesScanned) }
        }
        Task {
            for await folders in progress where isMapping {
                phase = .mapping(folders: folders)
            }
            phase = .done(await work.value)
        }
    }

    /// Full Disk Access arrived while the pane was asking for it.
    func accessArrived() {
        if case .needsAccess = phase { start() }
    }
}
