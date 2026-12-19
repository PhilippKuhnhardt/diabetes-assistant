import Foundation

/// A finished workout from Apple Health. `type` is HealthKit's activity number, `source` the app that recorded it.
public struct HealthWorkout: Codable, Hashable, Sendable {
    public let id: UUID
    public let type: Int
    public let start: Date
    public let end: Date
    public let source: String
    /// The recording app's bundle id; nil in older files.
    public let app: String?
    public let device: String?
    /// Without pauses.
    public let activeSeconds: Double
    public let energyKcal: Double?
    public let averageHeartRate: Double?
    public let distanceMeters: Double?

    public init(
        id: UUID, type: Int, start: Date, end: Date, source: String, app: String?, device: String?, activeSeconds: Double,
        energyKcal: Double?, averageHeartRate: Double?, distanceMeters: Double?
    ) {
        self.id = id
        self.type = type
        self.start = start
        self.end = end
        self.source = source
        self.app = app
        self.device = device
        self.activeSeconds = activeSeconds
        self.energyKcal = energyKcal
        self.averageHeartRate = averageHeartRate
        self.distanceMeters = distanceMeters
    }
}

/// Workouts as sport entries (user decision 2026-12-19, after checking 180 days of his data): strength training from
/// Strong is gym, running and cycling from Apple's workout app are jogging and light cardio, Slopes is his own kind
/// "Ski". Everything else stays out. Start and duration come from Apple Health.
public struct WorkoutImport: Codable, Equatable, Sendable {
    public struct Entered: Codable, Equatable, Sendable {
        public let id: String
        public let day: String
        public let text: String
        public init(id: String, day: String, text: String) {
            self.id = id
            self.day = day
            self.text = text
        }
    }
    public static let note = "Apple Health"
    public var on = true
    /// Workouts that ended before this stay out.
    public var since: Date
    /// Workouts already dealt with: one deleted in the diary must not come back.
    public var done: Set<UUID> = []
    /// Entered, but not shown to the user yet.
    public var unseen: [Entered] = []
    public init(since: Date) { self.since = since }

    /// `custom`: the user's own sport kinds, key to name.
    public static func kind(of workout: HealthWorkout, custom: [String: String]) -> String? {
        let apple = workout.app?.hasPrefix("com.apple.") == true
        switch workout.type {
        case 50 where workout.source == "Strong": return "gym"
        case 37 where apple: return "jogging"
        case 13 where apple: return "light_cardio"
        case 61 where workout.source == "Slopes": return custom.first { $0.value.lowercased() == "ski" }?.key
        default: return nil
        }
    }

    public func due(_ workouts: [HealthWorkout], custom: [String: String]) -> [HealthWorkout] {
        guard on else { return [] }
        return workouts.filter { $0.end >= since && !done.contains($0.id) && Self.kind(of: $0, custom: custom) != nil }
            .sorted { $0.start < $1.start }
    }

    /// Whether the user already entered this session. Typed times are rough (up to 20 min beside the workout in his
    /// data), so the same kind within 30 minutes is the same session; another kind only when it covers half the
    /// workout, or the bike right after the gym would be lost to a gym entry typed a little too long.
    public static func recorded(_ workout: HealthWorkout, kind: String, in timeline: [TimelineItem]) -> Bool {
        timeline.contains { item in
            guard item.kind == "exercise" else { return false }
            let end = item.at.addingTimeInterval((item.durationMinutes?.value ?? 0) * 60)
            let overlap = min(end, workout.end).timeIntervalSince(max(item.at, workout.start))
            if item.sportKind == kind && item.notes != note { return overlap >= -30 * 60 }
            return overlap >= workout.end.timeIntervalSince(workout.start) / 2
        }
    }
}

extension EntryForm {
    /// The workout's own id is the event id, so sending it again never stores it twice.
    public init(workout: HealthWorkout, kind: String) {
        self.init()
        self.kind = .exercise
        sportKind = kind
        duration = String(workout.minutes)
        chosenTime = workout.start
        notes = WorkoutImport.note
        eventID = workout.id.uuidString.lowercased()
    }
}

extension HealthWorkout {
    public var minutes: Int { max(1, Int((end.timeIntervalSince(start) / 60).rounded())) }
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
