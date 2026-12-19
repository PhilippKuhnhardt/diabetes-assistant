import Foundation

/// A finished workout from Apple Health. `type` is HealthKit's activity number, `source` the app that recorded it.
public struct HealthWorkout: Codable, Hashable, Sendable {
    public let id: UUID
    public let type: Int
    public let start: Date
    public let end: Date
    public let source: String
    public let device: String?
    /// Without pauses.
    public let activeSeconds: Double
    public let energyKcal: Double?
    public let averageHeartRate: Double?
    public let distanceMeters: Double?

    public init(
        id: UUID, type: Int, start: Date, end: Date, source: String, device: String?, activeSeconds: Double,
        energyKcal: Double?, averageHeartRate: Double?, distanceMeters: Double?
    ) {
        self.id = id
        self.type = type
        self.start = start
        self.end = end
        self.source = source
        self.device = device
        self.activeSeconds = activeSeconds
        self.energyKcal = energyKcal
        self.averageHeartRate = averageHeartRate
        self.distanceMeters = distanceMeters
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
