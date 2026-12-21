import Foundation

/// A meal's counted window while its handles are moved (mirrors the web page's editor, web/ui/day.tsx). The
/// limits come from the server, which also counts and checks what the window holds.
public struct WindowDraft: Equatable, Sendable {
    public enum Handle: String, CaseIterable, Sendable { case start, end }
    public struct Snap: Equatable, Sendable {
        public let at: Date
        public let label: String
        public init(at: Date, label: String) { (self.at, self.label) = (at, label) }
    }

    public private(set) var start: Date
    public private(set) var end: Date
    public private(set) var snapped: Snap?
    public let mealAt: Date
    public let automatic: ClosedRange<Date>
    private let limits: WindowLimits

    public init(meal: DayMeal, limits: WindowLimits) {
        let window = meal.window
        (start, end, mealAt) = (window.start, window.end, meal.at)
        automatic = (window.autoStart ?? window.start)...max(window.autoStart ?? window.start, window.autoEnd ?? window.end)
        self.limits = limits
    }

    public var isAutomatic: Bool { start == automatic.lowerBound && end == automatic.upperBound }
    public func at(_ handle: Handle) -> Date { handle == .start ? start : end }

    /// What the chart shows: both windows with some room, at most as far as the handles reach.
    public var view: ClosedRange<Date> {
        let from = min(start, automatic.lowerBound).addingTimeInterval(-45 * 60)
        let to = max(end, automatic.upperBound, mealAt.addingTimeInterval(240 * 60)).addingTimeInterval(75 * 60)
        return max(from, mealAt.addingTimeInterval(-limits.lead - 1800))...min(to, mealAt.addingTimeInterval(limits.max + 3600))
    }

    private var earliestEnd: Date { max(start, mealAt).addingTimeInterval(limits.min) }
    private func bounds(_ handle: Handle) -> ClosedRange<Date> {
        handle == .start
            ? mealAt.addingTimeInterval(-limits.lead)...mealAt.addingTimeInterval(limits.lag)
            : earliestEnd...max(earliestEnd, start.addingTimeInterval(limits.max))
    }

    /// Moves a handle to the full minute, or onto a target closer than `tolerance` seconds.
    public mutating func move(_ handle: Handle, to date: Date, targets: [Snap] = [], tolerance: TimeInterval = 0) {
        let bounds = bounds(handle)
        func clamp(_ date: Date) -> Date { min(bounds.upperBound, max(bounds.lowerBound, date)) }
        let wanted = clamp(date)
        func distance(_ snap: Snap) -> TimeInterval { abs(snap.at.timeIntervalSince(wanted)) }
        snapped = targets.filter { bounds.contains($0.at) && distance($0) <= tolerance }.min { distance($0) < distance($1) }
        let minute = Date(timeIntervalSince1970: (wanted.timeIntervalSince1970 / 60).rounded() * 60)
        let place = snapped?.at ?? clamp(minute)
        if handle == .end { end = place } else {
            start = place
            end = min(max(end, earliestEnd), start.addingTimeInterval(limits.max))
        }
    }

    public mutating func reset() { (start, end, snapped) = (automatic.lowerBound, automatic.upperBound, nil) }
}

/// How far a manual window may reach (core window.rs `limits`).
public struct WindowLimits: Codable, Equatable, Sendable {
    public let leadMinutes: Double
    public let lagMinutes: Double
    public let minMinutes: Double
    public let maxMinutes: Double
    var lead: TimeInterval { leadMinutes * 60 }
    var lag: TimeInterval { lagMinutes * 60 }
    var min: TimeInterval { minMinutes * 60 }
    var max: TimeInterval { maxMinutes * 60 }
}

/// What a candidate window counts.
public struct WindowPreview: Codable, Sendable {
    public struct Reading: Codable, Sendable { public let value: Num? }
    public let start: Reading
    public let end: Reading
    public let deltaMgdl: Num?
    public let carbsG: Num
    public let rapidUnits: Num
    public let missingGlucose: Bool
    public let problem: String?
}
