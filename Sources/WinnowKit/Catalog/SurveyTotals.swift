import Foundation

/// The two figures a survey produces, held apart on purpose.
///
/// Both the CLI report and the menu bar app used to compute this split
/// themselves, which is one divergence away from the app and the terminal
/// disagreeing about the same disk. It lives here so there is one answer, and
/// so the arithmetic can be tested without a screen.
public struct SurveyTotals: Sendable, Equatable {
    /// Bytes that, once freed, stay freed.
    public var lasting: Int64 = 0
    /// Items contributing to ``lasting``. Rows measured at zero are not
    /// counted: "across 36 items" reads as 36 things to clear.
    public var lastingCount = 0
    /// Bytes in caches that refill within minutes. Reported on its own and
    /// never added to ``lasting`` — see ``Refill``.
    public var returning: Int64 = 0
    public var returningCount = 0

    /// - Parameter floor: ignore anything smaller. Pass the display threshold
    ///   when the headline sits under a filtered list, so the figure and the
    ///   list describe the same set; pass 0 to account for everything measured.
    public init(_ findings: [Finding], atLeast floor: Int64 = 0) {
        for finding in findings {
            // Advice-only targets have no measurement of their own: the tool
            // that owns the space is the only thing that can report it.
            guard !finding.isAdviceOnly else { continue }
            let bytes = finding.total.reclaimable
            guard bytes >= floor else { continue }

            if finding.target.refill.isWorthCounting {
                lasting += bytes
                if bytes > 0 { lastingCount += 1 }
            } else if bytes > 0 {
                returning += bytes
                returningCount += 1
            }
        }
    }
}
