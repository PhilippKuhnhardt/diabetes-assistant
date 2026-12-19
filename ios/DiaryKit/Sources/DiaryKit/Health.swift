import Foundation

/// A finished workout from Apple Health. `type` is HealthKit's activity number, which the user assigns to a sport kind.
public struct HealthWorkout: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let type: Int
    public let start: Date
    public let end: Date

    public init(id: UUID, type: Int, start: Date, end: Date) {
        self.id = id
        self.type = type
        self.start = start
        self.end = end
    }
    public var minutes: Int { max(1, Int((end.timeIntervalSince(start) / 60).rounded())) }
}

/// Which workouts become sport entries. Only kinds the user assigned are entered: a session changes the dose
/// help through its kind's effect, so the app never guesses the kind.
public struct WorkoutImport: Codable, Equatable, Sendable {
    /// Workouts that ended before the switch was turned on stay out.
    public var since: Date?
    /// Activity number to sport kind.
    public var kinds: [Int: String] = [:]
    /// Workouts already dealt with: one deleted in the diary must not come back.
    public var done: Set<UUID> = []
    public init() {}

    public func due(_ workouts: [HealthWorkout]) -> [HealthWorkout] {
        guard let since else { return [] }
        return workouts.filter { $0.end >= since && kinds[$0.type] != nil && !done.contains($0.id) }
            .sorted { $0.start < $1.start }
    }

    /// A session already in the diary at that time, entered by hand, is not entered a second time.
    public static func recorded(_ workout: HealthWorkout, in timeline: [TimelineItem]) -> Bool {
        timeline.contains { item in
            guard item.kind == "exercise" else { return false }
            return item.at < workout.end && item.at.addingTimeInterval((item.durationMinutes?.value ?? 0) * 60) > workout.start
        }
    }

    /// The workout's own id is the event id, so sending it again never stores it twice.
    public func form(for workout: HealthWorkout) -> EntryForm? {
        guard let kind = kinds[workout.type] else { return nil }
        var form = EntryForm()
        form.kind = .exercise
        form.sportKind = kind
        form.duration = String(workout.minutes)
        form.chosenTime = workout.start
        form.notes = "Apple Health"
        form.eventID = workout.id.uuidString.lowercased()
        return form
    }
}

/// Steps per quarter of an hour and the workouts, kept on the device for a one-off evaluation.
public struct HealthExport: Codable, Sendable {
    public struct Steps: Codable, Sendable {
        public let at: Date
        public let count: Int
        public init(at: Date, count: Int) {
            self.at = at
            self.count = count
        }
    }
    public let createdAt: Date
    public let steps: [Steps]
    public let workouts: [HealthWorkout]
    public init(createdAt: Date, steps: [Steps], workouts: [HealthWorkout]) {
        self.createdAt = createdAt
        self.steps = steps
        self.workouts = workouts
    }
}
