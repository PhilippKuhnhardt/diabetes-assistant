import Foundation

// The deeper analysis of GET /api/summary (core analysis/, forecast.rs; web/ui/analysis.tsx). The server
// computes everything; these types only carry it to the screen. A settings change the analysis offers comes as
// `apply` and is posted back to /api/settings unchanged.

/// How far meals ended from the Automatik's expectation: the typical miss and its direction.
public struct MissCell: Codable, Sendable, Hashable {
    public let count: Int
    public let medianAbsDeviationMgdl: Num?
    public let medianDeviationMgdl: Num?
}

/// The miss week by week per meal kind; `drift` says a miss kept its sign for weeks ("up", "down").
public struct MissTrend: Codable, Sendable {
    public struct Week: Codable, Sendable, Hashable {
        public let start: String
        public let end: String
    }
    public struct Kind: Codable, Sendable {
        public let weeks: [MissCell]
        public let drift: String?
    }
    public let weeks: [Week]
    public let kinds: [String: Kind]
}

/// The miss split by carb certainty ("weighed", "known", "unsure", "none") and the "Schnell" mark ("fast", "other").
public struct Misses: Codable, Sendable {
    public let certainty: [String: MissCell]
    public let fast: [String: MissCell]
}

public struct SportAnalysis: Codable, Sendable {
    public struct Kind: Codable, Sendable, Identifiable {
        public let kind: String?
        public let label: String
        public let sessionCount: Int
        public let mealCount: Int
        public let effectCount: Int
        public let medianAppliedMgdl: Num?
        public let medianEffectMgdl: Num?
        public let standardDropMgdl: Num?
        public let suggestedDropMgdl: Num?
        /// The settings change for a better standard, or null when the standard fits or too few meals count.
        public let apply: JSONValue?
        public var id: String { kind ?? label }
    }
    public struct Meal: Codable, Sendable, Identifiable {
        public let id: String
        public let meal: MealKind?
        public let start: Date
        public let excluded: Bool
        public let effectMgdl: Num?
        public let appliedMgdl: Num?
        public let shared: Bool
        public let reason: String?
    }
    public struct Session: Codable, Sendable, Identifiable {
        public let label: String
        public let start: Date
        public let end: Date?
        public let durationMinutes: Int?
        public let meals: [Meal]
        public var id: Date { start }
    }
    public let kinds: [Kind]
    public let sessions: [Session]
    public let lookbackMinutes: Int
}

/// Below 80, in range, above 160 at the endpoint for one variant of the Automatik on the backtest's meals.
public struct RangeCounts: Codable, Sendable, Hashable {
    public let below: Int
    public let inRange: Int
    public let above: Int
    public let medianGlucose: Num?
}

/// How the Automatik derives its factor, its alternatives and what each control would change.
public struct Derivation: Codable, Sendable {
    public struct Weight: Codable, Sendable, Hashable {
        public let ageDays: Int
        public let weight: Num
    }
    /// A typical meal of each kind with the factor and the dose it gives.
    public struct Example: Codable, Sendable, Identifiable {
        public let meal: MealKind
        public let dayType: String?
        public let count: Int
        public let minMeals: Int
        public let unitsPerKe: Num?
        public let carbsG: Num?
        public let isf: Num?
        public let carbUnits: Num?
        public let surchargeUnits: Num?
        public let totalUnits: Num?
        public var id: String { meal.rawValue + (dayType ?? "") }
    }
    public struct Option: Codable, Sendable, Identifiable {
        public let lookbackDays: Int
        public let halfLifeDays: Num
        public let percentile: Num
        public let surchargeMgdl: Num
        public let below: Int
        public let inRange: Int
        public let above: Int
        public let medianGlucose: Num?
        /// The controls that differ from the current setting.
        public let changes: [String]
        public let deltaBelow: Int?
        public let deltaAbove: Int?
        public let deltaMedianGlucose: Num?
        public let apply: JSONValue?
        public var id: String { "\(lookbackDays)/\(halfLifeDays.value)/\(percentile.value)/\(surchargeMgdl.value)" }
        public var range: RangeCounts { RangeCounts(below: below, inRange: inRange, above: above, medianGlucose: medianGlucose) }
    }
    public struct Point: Codable, Sendable, Hashable {
        public let below: Int
        public let above: Int
    }
    public struct Tradeoffs: Codable, Sendable {
        public let mealCount: Int
        public let current: Option
        public let line: [Option]
        public let cloud: [Point]
    }
    /// One control with each of its values tried alone; `verdict` is better, shift or none.
    public struct Tuning: Codable, Sendable, Identifiable {
        public struct Choice: Codable, Sendable, Identifiable {
            public let value: Num
            public let active: Bool
            public let best: Bool
            public let below: Int
            public let inRange: Int
            public let above: Int
            public let medianGlucose: Num?
            public let apply: JSONValue?
            public var id: Double { value.value }
            public var range: RangeCounts { RangeCounts(below: below, inRange: inRange, above: above, medianGlucose: medianGlucose) }
        }
        public let key: String
        public let verdict: String
        public let noiseMeals: Num
        public let mealCount: Int
        public let options: [Choice]
        public var id: String { key }
    }
    public let percentile: Num
    public let halfLifeDays: Num
    public let lookbackDays: Int
    public let activeSurchargeMgdl: Num
    public let doseTargetMgdl: Num
    public let backtestDays: Int
    public let minMeals: Int
    public let weights: [Weight]
    public let examples: [Example]
    public let tradeoffs: Tradeoffs?
    public let tuning: [Tuning]
}

/// Work against free breakfasts: the stress surcharge, also per free day.
public struct DayTypeRatios: Codable, Sendable {
    public struct Single: Codable, Sendable, Hashable {
        public let day: String
        public let surcharge: Num
    }
    public struct Kind: Codable, Sendable {
        public let workCount: Int
        public let workMedian: Num?
        public let freeCount: Int
        public let freeMedian: Num?
        public let surcharge: Num?
        public let singles: [Single]
        public let singleMedian: Num?
        public let singleMin: Num?
        public let singleMax: Num?
    }
    public let days: Int
    public let referenceDays: Int
    public let neighbours: Int
    public let meals: [String: Kind]
}
