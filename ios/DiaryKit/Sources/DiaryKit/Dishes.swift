import Foundation

/// The dish catalogue (GET /api/dishes, app/services/dishes.py `view`); every change answers with it afresh.
public struct DishCatalog: Codable, Sendable {
    public let days: Int
    public let dishes: [CatalogDish]
    public let categories: [String]
}

/// A dish with its numbers (core dishes.rs): how often it was eaten, its typical carbs and how it turned out.
public struct CatalogDish: Codable, Sendable, Identifiable, Hashable {
    public struct Outcome: Codable, Sendable, Hashable {
        public let meals: Int
        public let valid: Int
        public let deltaMgdl: Int?
        public let endMgdl: Int?
    }

    /// A main meal of the dish with the usual factor's ratio.
    public struct Meal: Codable, Sendable, Hashable, Identifiable {
        public let day: String
        public let meal: MealKind?
        public let mealId: String
        public let carbsG: Num?
        public let rapidUnits: Num?
        public let factor: Num?
        public let g0Mgdl: Num?
        public let gEndMgdl: Num?
        public let excluded: Bool
        public let place: String?
        public let ratio: Num?

        public var id: String { mealId }
        /// The ratio to the usual factor as the page shows it: "+12 %", "−5 %", "±0 %".
        public var ratioText: String? {
            guard let ratio else { return nil }
            let value = Int(((ratio.value - 1) * 100).rounded())
            return (value > 0 ? "+" : value < 0 ? "−" : "±") + "\(abs(value)) %"
        }
    }

    public let id: Int
    public let name: String
    public let category: String?
    public let archived: Bool
    public let count: Int
    public let typicalCarbs: Int?
    public let hint: String
    public let outcome: Outcome
    public let history: [Meal]
}
