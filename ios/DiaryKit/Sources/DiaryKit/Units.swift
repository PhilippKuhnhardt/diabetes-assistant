import Foundation

/// How numbers are shown. The server and everything stored stay in mg/dL, grams and IE per KE
/// (web/ui/units.ts is the reference).
public struct Units: Sendable, Equatable {
    public static let mgdlPerMmol = 18.0182
    public let mmol: Bool
    private let carbs: String
    private let locale: Locale

    public init(glucose: String = "mgdl", carbs: String = "ke", locale: Locale = .current) {
        mmol = glucose == "mmol"
        self.carbs = carbs
        self.locale = locale
    }

    public var glucoseUnit: String { mmol ? "mmol/L" : "mg/dL" }
    public var factorUnit: String { carbs == "g" ? "g/IE" : carbs == "be" ? "IE/BE" : "IE/KE" }

    public func number(_ value: Double, digits: Int = 1) -> String {
        value.formatted(.number.precision(.fractionLength(0...digits)).locale(locale))
    }
    public func glucoseValue(_ mgdl: Double) -> Double { mmol ? mgdl / Self.mgdlPerMmol : mgdl }
    public func glucose(_ mgdl: Double) -> String {
        glucoseValue(mgdl).formatted(.number.precision(.fractionLength(mmol ? 1 : 0)).locale(locale))
    }
    /// A signed change, with a real minus.
    public func change(_ mgdl: Double) -> String {
        (mgdl > 0 ? "+" : mgdl < 0 ? "−" : "±") + glucose(abs(mgdl))
    }
    public func factor(_ unitsPerKe: Double) -> String {
        let value = carbs == "g" ? 10 / unitsPerKe : carbs == "be" ? unitsPerKe * 1.2 : unitsPerKe
        return number(value, digits: carbs == "g" ? 1 : 2)
    }
}
