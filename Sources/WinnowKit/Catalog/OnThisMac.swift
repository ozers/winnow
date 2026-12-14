import Foundation

extension Catalog {
    /// The catalog with what was found on this Mac added: app caches (see
    /// ``AppCaches``), device backups (see ``DeviceBackups``), removed
    /// apps' leftovers (see ``Leftovers``) and launch agents whose program is
    /// gone (see ``LaunchItems``). What a
    /// survey measures and, built again at the moment of removal, what the
    /// engine allows.
    ///
    /// Leftovers are found first and app caches stay out of them: a removed
    /// app's folder goes whole, so a cache inside it is already counted there.
    public static func onThisMac() -> [Target] {
        let running = RunningPrograms.now()
        let leftovers = Leftovers.currentTargets()
        let caches = AppCaches.currentTargets(
            excludingPaths: CatalogAccess.permittedPaths(in: targets),
            excludingTrees: Set(leftovers.flatMap(\.paths))
        )
        let found = targets + caches + StaleExtensions.currentTargets(running: running)
            + SupersededTools.currentTargets(running: running)
            + DeviceBackups.currentTargets() + leftovers + LaunchItems.currentTargets()
        return found.map { target in
            var target = target
            target.openApp = target.quitFirst.first(where: running.isOpen(app:))
            return target
        }
    }
}
