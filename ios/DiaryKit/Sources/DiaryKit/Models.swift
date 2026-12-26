import Foundation

// The server's answers as the app reads them (web/api.ts and web/core-types.ts are the reference).
// Only the fields the app shows are listed.

public enum MealKind: String, Codable, Sendable { case breakfast, lunch, dinner }
public enum Certainty: String, Codable, Sendable, CaseIterable { case unsure, known, weighed }
public enum FatLevel: String, Codable, Sendable, CaseIterable { case none, normal, fat }

public struct Named: Codable, Hashable, Sendable, Identifiable {
    public let id: Int
    public let name: String
}

public struct CurrentGlucose: Codable, Sendable {
    public let glucoseMgdl: Num?
    public let glucoseAt: Date?
    public let fresh: Bool
    public let status: String
    public let trendDirection: String?
    public let trendDeltaMgdl: Num?
    public let trendMinutes: Num?
}

public struct SettingsView: Codable, Sendable {
    public let version: Int
    public let connected: Bool
    public let settings: Settings
    public let travel: Travel
}

/// The zone the app calculates with right now.
public struct Travel: Codable, Sendable { public let current: String }

public struct Settings: Codable, Sendable {
    public let timezone: String
    public let glucoseUnit: String
    public let carbUnit: String
    public let lowLimitMgdl: Num
    public let highLimitMgdl: Num
    public let basalDefaultUnits: Num
    // Keys are sport kinds, so they are read as sent (see `SportKinds`).
    public let sportEffectsMgdl: [String: Num]
    public let sportDurationsMinutes: [String: Num]
    public let sportCustom: [String: String]
    public let sportHidden: [String]
}

// MARK: The day

public struct DayPayload: Codable, Sendable {
    public let day: String
    public let connected: Bool
    public let dayStart: Date
    public let dayEnd: Date
    public let dayType: String?
    public let vacation: Bool
    public let review: DayReview
    public let syncError: String?
    public let profileSyncError: String?
    public let meals: [DayMeal]
    public let timeline: [TimelineItem]
    public let basal: [BasalRow]
    public let entries: [GlucosePoint]
    public let targetBands: [TargetBand]
    public let placeOptions: [Named]
    public let dishOptions: [Named]
    public let windowLimits: WindowLimits?
}

public struct DayReview: Codable, Sendable {
    public let total: Int?
    public let unchecked: Int?
    public let checkable: Bool?
    public let done: Bool?
}

public struct GlucosePoint: Codable, Hashable, Sendable {
    public let at: Date
    public let sgv: Num
    public let tone: String
}

public struct TargetBand: Codable, Hashable, Sendable {
    public let from: Date
    public let to: Date
    public let lowMgdl: Num
    public let highMgdl: Num
}

public struct BasalRow: Codable, Sendable, Identifiable {
    public let id: String
    public let at: Date
    public let units: Num
}

public struct DayMeal: Codable, Sendable, Identifiable {
    public let id: String
    public let sourceId: String
    public let at: Date
    public let meal: MealKind
    public let notes: String
    public let review: MealReview
    public let calculation: MealCalculation
    public let dish: Named?
    public let excluded: Bool
    public let window: MealWindow
    public let vacation: Bool
}

public struct MealReview: Codable, Sendable {
    public let open: [String]
    public let excludable: Bool
    public let checked: Bool?
    public let checkable: Bool?
}

/// The meal's factor, or only the reason why there is none.
public struct MealCalculation: Codable, Sendable {
    public let factorUnitsPerKe: Num?
    public let reason: String?
    public let carbsTotal: Num?
    public let rapidUnitsInWindow: Num?
    public let deltaMgdl: Num?
}

public struct MealWindow: Codable, Sendable {
    public let start: Date
    public let end: Date
    public let autoStart: Date?
    public let autoEnd: Date?
    public let manual: Bool
}

public struct TimelineItem: Codable, Sendable, Identifiable {
    public let id: String
    public let at: Date
    public let kind: String
    public let carbs: Num?
    public let insulin: Num?
    public let basalUnits: Num?
    public let durationMinutes: Num?
    public let sportKind: String?
    public let notes: String
    public let carbsCertainty: Certainty?
    public let fatProtein: Bool
    public let fast: Bool
    /// "Spätanstieg" (since 2026-12-20; older servers leave it out).
    public let late: Bool?
    public let place: Named?
    public let dish: Named?
    public let eventId: String?
    public let fpeLevel: FatLevel?
    public let split: SplitPlan?
    public let description: String
    public let glucoseMgdl: Num?
    public let mealId: String?
    public let sportEffectMgdl: Num?
    public let sportEffectCustom: Bool?
    public let sportMinutes: Num?
    public let sportMinutesCustom: Bool?
    public let sportShares: [SportShare]?
    public let sportRestMgdl: Num?
    public let sportEffectUntil: Date?
    /// The calculated fat/protein surcharge the entry was saved with; nil means the static one.
    public let surcharge: JSONValue?

    /// Blood glucose readings can only be deleted, entries of other tools only be read.
    public var editable: Bool { kind != "other" && kind != "finger" }
    /// Counted on the device but not yet numbered by Nightscout, so it cannot be changed for the moment.
    public var pending: Bool { id.hasPrefix("pending:") }
}

/// What a meal gets of a session's effect, as a drop.
public struct SportShare: Codable, Sendable {
    public let mealId: String
    public let meal: MealKind
    public let effectMgdl: Num
}

/// A dish "+" offers with one tap (core dishes.rs `quick_picks`).
public struct QuickPick: Codable, Hashable, Sendable, Identifiable {
    public let dishId: Int
    public let name: String
    public let reason: String
    public let carbsG: Double?
    public var id: Int { dishId }
}

public struct QuickPicks: Codable, Sendable {
    public struct Place: Codable, Sendable { public let name: String? }
    public let place: Place?
    public let picks: [QuickPick]
}

public struct WeekView: Codable, Sendable {
    public let date: String
    public let today: String
    public let week: Int
    public let days: [WeekDay]
}

public struct WeekDay: Codable, Sendable, Identifiable {
    public let day: String
    public let future: Bool
    public let meals: Int?
    public let unchecked: Int?
    public let tasks: Int?
    public let done: Bool?
    public var id: String { day }
}

/// Past days with something unchecked; `tasks` of a day's meals have no factor.
public struct PendingReview: Codable, Sendable {
    public let open: [OpenDay]?
}

public struct OpenDay: Codable, Sendable, Identifiable {
    public let day: String
    public let unchecked: Int
    public let tasks: Int
    public var id: String { day }
}

/// The planned second part of a split, as the entry's note holds it.
public struct SplitPlan: Codable, Sendable {
    public let units: Num
    public let delayMinutes: Int
}

// MARK: The entry form

public struct EntryPreview: Codable, Sendable {
    public let day: String
    public let assignment: Assignment?
    public let basalUnits: Num
    public let dayType: DayTypeView?
    public let split: SplitChip?
    public let place: PlaceRow?
    public let onBoard: OnBoard?
    public let dose: Dose
    public let merge: Merge?
}

public struct Assignment: Codable, Sendable {
    public let meal: MealKind?
    public let at: Date?
    public let ownMeal: MealKind
    public let snack: Bool
    public let ownMealTaken: Bool
    public let close: CloseView?
}

public struct CloseView: Codable, Sendable {
    public let meal: MealKind
    public let at: Date
    public let end: Date
    public let active: Bool
}

public struct DayTypeView: Codable, Sendable { public let value: String? }

public struct SplitChip: Codable, Sendable {
    public let firstPercent: Num
    public let active: Bool
    public let dueAt: Date
}

public struct PlaceRow: Codable, Sendable {
    public struct Option: Codable, Sendable, Identifiable {
        public let id: Int
        public let name: String
        public let quick: Bool
    }
    public let options: [Option]
    public let placeId: Int?
}

public struct Merge: Codable, Sendable {
    public let id: String
    public let at: Date
    public let carbs: Num
}

/// The dose help, or (`message`) why there is none.
public struct Dose: Codable, Sendable {
    public let message: String?
    public let options: [DoseOption]?
    public let slider: DoseSlider?
    public let check: String?
    public let carbsG: Num?
    public let glucoseMgdl: Num?
    public let glucoseAt: Date?
    public let glucoseFresh: Bool?
    public let glucoseSource: String?
    public let unitsPerKe: Num?
    public let autoUnitsPerKe: Num?
    public let autoFactorCount: Int?
    public let autoFactorMinMeals: Int?
    public let factorSource: String?
    public let breakfastFactorCount: Int?
    public let breakfastFactorDays: Int?
    public let surchargeLevels: Bool?
    public let surchargeChoice: SurchargeOffer?
    public let fingerOffer: Bool?
    public let openInsulin: OpenInsulin?
    public let activityChangeMgdl: Num?
    public let activityUnits: Num?
    public let correctionRest: CorrectionRest?
    public let basalDrift: BasalDriftHelp?
    public let onBoard: OnBoard?
    public let reason: String?

    public var available: Bool { options != nil }
}

/// The choice between the static and the calculated surcharge; the server sends `false` when there is none.
public struct SurchargeOffer: Codable, Sendable {
    public struct Choice: Codable, Sendable {
        public let mode: String
        public let staticMgdl: Num?
        public let staticFat: Bool
        public let fpe: Num
        public let fpeMgdl: Num
        public let fpeMinutes: Double
        public let fatG: Num?
        public let proteinG: Num?
    }
    public let choice: Choice?

    public init(from decoder: any Decoder) throws {
        if (try? decoder.singleValueContainer().decode(Bool.self)) != nil { choice = nil } else {
            choice = try Choice(from: decoder)
        }
    }
    public func encode(to encoder: any Encoder) throws { try choice.encode(to: encoder) }
}

public struct DoseOption: Codable, Sendable, Identifiable {
    public let variant: String
    public let units: Num
    public let expectedMgdl: Num?
    public let savable: Bool
    public let laterUnits: Num?
    public let laterAt: Date?
    public let dueAt: Date?
    public let plannedUnits: Num?
    public var id: String { variant }
}

public struct DoseSlider: Codable, Sendable {
    public let minUnits: Num
    public let maxUnits: Num
    public let recommendedUnits: Num
    public let normalUnits: Num
    public let corridorMgdl: [Num]
    public let expectedMgdl: Num?
    public let isfMgdlPerUnit: Num?
    public let firstPercent: Num?
    public let laterAt: Date?
    public let laterUnits: Num?
}

public struct CorrectionRest: Codable, Sendable {
    public let percent: Int
    public let appliedMgdl: Num
}

public struct BasalDriftHelp: Codable, Sendable {
    public let minutes: Num
    public let mgdl: Num
    public let units: Num?
}

/// Insulin still missing now and, with carbs, the dose without and with it (core open_insulin.rs).
public struct OpenInsulin: Codable, Sendable {
    public let units: Num
    public let plannedUnits: Num?
    public let dueAt: Date
    public let state: String
    public let withRest: Bool
    public let foodUnits: Num?
    public let totalUnits: Num?
}

/// What still acts ("Wirkt noch").
public struct OnBoard: Codable, Sendable {
    public struct Sport: Codable, Sendable {
        public let at: Date
        public let kind: String
        public let remainingMgdl: Num
    }
    public let insulinUnits: Num
    public let loweringMgdl: Num
    public let loweringUntil: Date?
    public let raisingMgdl: Num
    public let raisingUntil: Date?
    public let carbsMgdl: Num
    public let surchargeMgdl: Num
    public let driftMgdl: Num
    public let carbsRemainingG: Num
    public let expectedMgdl: Num?
    public let expectedLowMgdl: Num?
    public let expectedHighMgdl: Num?
    public let expectedAt: Date?
    public let freshMealAt: Date?
    public let sports: [Sport]
    public let openInsulin: OpenInsulin?
}

public struct EntrySaved: Codable, Sendable {
    public struct Merged: Codable, Sendable {
        public let id: String
        public let at: Date
        public let carbs: Num
    }
    public let day: String
    public let kind: String
    public let eventId: String
    public let id: String?
    public let merged: Merged?
    public let splitUnits: Num?
    public let insulin: Num
    public let basal: BasalSaved?
    public let basalError: String?
    public let dayView: DayPayload
}

public struct BasalSaved: Codable, Sendable {
    public let id: String
    public let day: String?
    public let nightscoutSynced: Bool
}

public struct EntryEdited: Codable, Sendable {
    public let day: String
    public let dayView: DayPayload?
}

// MARK: The analysis

public struct Summary: Codable, Sendable {
    public let days: Int
    public let groups: [String: MealGroup]
    public let night: NightOverview
    public let basalDrift: DriftOverview
    public let syncErrorDays: [String]
    // The deeper analysis (web/ui/analysis.tsx); optional so an older server's answer still decodes.
    public let profileSyncError: String?
    public let trend: MissTrend?
    public let misses: Misses?
    public let sportAnalysis: SportAnalysis?
    public let suggestionDerivation: Derivation?
    public let dayTypeRatio: DayTypeRatios?
}

public struct MealGroup: Codable, Sendable {
    public let validCount: Int
    public let expectedCount: Int
    public let medianUnitsPerKe: Num?
    public let medianAbsDeviationMgdl: Num?
    public let medianDeviationMgdl: Num?
    public let suggestion: Suggestion?
    public let calculations: [MealItem]
}

public struct Suggestion: Codable, Sendable {
    public let autoUnitsPerKe: Num?
    public let count: Int
    public let minMeals: Int
}

public struct MealItem: Codable, Sendable, Identifiable {
    public let id: String
    public let day: String
    public let at: Date?
    public let unitsPerKe: Num?
    public let expectedUnitsPerKe: Num?
    public let carbsTotal: Num?
    public let rapidUnitsInWindow: Num?
    public let deviationMgdl: Num?
    public let dish: String?
    public let excluded: Bool
    public let reason: String?
    public let certainty: Certainty?
    public let fast: Bool?
    public let strongOutlier: Bool?
    public let manualWindow: Bool?
}

public struct NightOverview: Codable, Sendable {
    public let count: Int
    public let medianMinimumGlucose: Num?
    public let medianDropMgdl: Num?
    public let medianRiseMgdl: Num?
    public let nights: [NightRow]?
}

/// One night (core analysis night.rs): complete with its low, drop and rise, or only the reason it is missing.
public struct NightRow: Codable, Sendable, Identifiable {
    public let day: String
    public let reason: String?
    public let basalUnits: Num?
    public let carbsG: Num?
    public let startGlucose: Num?
    public let minimumGlucose: Num?
    public let minimumAt: Date?
    public let morningDoseAt: Date?
    public let dropMgdl: Num?
    public let riseMgdl: Num?
    public var id: String { day }
    public var complete: Bool { minimumGlucose != nil && startGlucose != nil }
}

public struct DriftOverview: Codable, Sendable {
    public struct Night: Codable, Sendable, Identifiable {
        public let morning: String
        public let rateMgdlPerHour: Num?
        public let basalChanged: Bool?
        public let basalUnits: Num?
        public let deltaMgdl: Num?
        public let hours: Num?
        public let dayRateMgdlPerHour: Num?
        public var id: String { morning }
    }
    /// A change of the basal dose against the drift before and after it.
    public struct Adjustment: Codable, Sendable, Identifiable {
        public let day: String
        public let fromUnits: Num
        public let toUnits: Num
        public let beforeRateMgdlPerHour: Num?
        public let afterRateMgdlPerHour: Num?
        public let afterCount: Int
        public let needed: Int
        /// fits, too_little, too_much or early.
        public let verdict: String
        public var id: String { day }
    }
    public let applied: Bool
    public let rateMgdlPerHour: Num?
    public let nights: [Night]
    public let adjustments: [Adjustment]?
    public let nightsPerDay: Int?
    public let doseMgdl: Num?
    public let doseMinutes: Int?
    public let fitRateMgdlPerHour: Num?
}
